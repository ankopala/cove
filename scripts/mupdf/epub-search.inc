
/* MuPDF flattens both line and block boundaries to spaces for search.
 * A taken FLOW_SBREAK, unlike FLOW_SPACE or FLOW_BREAK, has no separator
 * in the book. Match its adjacent baselines to the extracted page. */
typedef struct
{
	fz_stext_block *block;
	fz_stext_line *line;
	float top, bottom, left, margin;
} cove_search_cursor;

static void
cove_next_line(cove_search_cursor *cursor)
{
	if (cursor->line)
		cursor->line = cursor->line->next;
	while (!cursor->line && cursor->block)
	{
		fz_stext_block *block = cursor->block;
		cursor->block = block->next;
		if (block->type == FZ_STEXT_BLOCK_TEXT)
			cursor->line = block->u.t.first_line;
	}
}

/* Local writing modes center the label box on the surrounding text.
 * Text extraction and wrap matching need the original column baseline. */
static float
cove_text_baseline(fz_html_flow *flow)
{
	return (flow->horizontal_run || flow->vertical_label) ? flow->y - 0.3f * (flow->h - flow->box->s.layout.em) : flow->y;
}

static void
cove_join_wrap(fz_context *ctx, fz_stext_page *text, cove_search_cursor *cursor,
	fz_html_flow *before, fz_html_flow *after)
{
	float y = cove_text_baseline(before) - cursor->top + cursor->margin;
	while (cursor->line)
	{
		fz_stext_line *line = cursor->line;
		fz_stext_char *last = line->last_char, *first, *marker;
		if (last && last->origin.y > y + 0.5f)
			return;
		cove_next_line(cursor);
		if (!last || !cursor->line || fabsf(last->origin.y - y) > 0.5f)
			continue;
		first = cursor->line->first_char;
		if (!first || fabsf(first->origin.y - (cove_text_baseline(after) - cursor->top + cursor->margin)) > 0.5f ||
			fabsf(first->origin.x - (after->x + cursor->left)) > 0.5f)
			continue;

		/* A terminal soft hyphen is MuPDF's zero-width join marker. Its
		 * flattener omits it from both the string and the position map.
		 * Only this temporary search page changes, never selection or copy. */
		marker = fz_pool_alloc(ctx, text->pool, sizeof(*marker));
		marker->c = 0xad;
		line->last_char = last->next = marker;
		return;
	}
}

static void
cove_search_boxes(fz_context *ctx, fz_html_box *box, fz_stext_page *text, cove_search_cursor *cursor)
{
	for (; box && cursor->line; box = box->next)
	{
		fz_html_flow *flow, *prev = NULL;
		if (box->type != BOX_FLOW)
		{
			cove_search_boxes(ctx, box->down, text, cursor);
			continue;
		}
		if (box->s.layout.b < cursor->top || box->s.layout.y >= cursor->bottom)
			continue;
		for (flow = box->u.flow.head; flow && cursor->line; flow = flow->next)
		{
			if (flow->type == FLOW_ANCHOR)
				continue;
			if (flow->type == FLOW_SBREAK && flow->breaks_line && prev && prev->type == FLOW_WORD &&
				prev->y >= cursor->top && prev->y < cursor->bottom)
			{
				fz_html_flow *next = flow->next;
				while (next && next->type == FLOW_ANCHOR)
					next = next->next;
				if (next && next->type == FLOW_WORD && next->y < cursor->bottom)
					cove_join_wrap(ctx, text, cursor, prev, next);
			}
			prev = flow;
		}
	}
}

void
cove_epub_prepare_search(fz_context *ctx, fz_page *page_, fz_stext_page *text)
{
	epub_page *page;
	cove_search_cursor cursor = { 0 };
	if (page_->run_page_contents != epub_run_page)
		return;
	page = (epub_page *)page_;
	cursor.block = text->first_block;
	cursor.top = page->number * page->html->page_h;
	cursor.bottom = cursor.top + page->html->page_h;
	cursor.left = page->html->page_margin[L];
	cursor.margin = page->html->page_margin[T];
	cove_next_line(&cursor);
	cove_search_boxes(ctx, page->html->tree.root, text, &cursor);
}
