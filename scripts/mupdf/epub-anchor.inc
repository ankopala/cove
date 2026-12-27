
/* Pagination already measured every chapter. Use its transformed page box
 * without loading the HTML again after eviction from the MuPDF store.
 * The location lookup refreshes invalidated chapter counts before use. */
int
cove_epub_page_bounds(fz_context *ctx, fz_document *doc_, int number, fz_rect *bounds)
{
	epub_document *doc = (epub_document *)doc_;
	fz_location loc;
	if (doc_->make_bookmark != epub_make_bookmark)
		return 0;
	loc = fz_location_from_page_number(ctx, doc_, number);
	if (loc.chapter < 0 || loc.chapter >= doc->spine_len)
		return 0;
	*bounds = doc->spine[loc.chapter]->page_bounds;
	return !fz_is_empty_rect(*bounds);
}

/* Included after epub-doc.c. MuPDF's own bookmarks are flow pointers.
 * Count UTF-8 bytes instead of nodes: layout may split a word into nodes.
 * Images occupy one unit. Spaces and discretionary breaks are ignored. */
typedef struct
{
	int64_t cursor, requested;
	float start, end, target;
	int64_t offset;
	float x, y;
	int vertical;
} cove_anchor_scan;

static int
cove_scan_boxes(fz_html_box *box, cove_anchor_scan *scan)
{
	for (; box; box = box->next)
	{
		fz_html_flow *flow;
		if (box->type != BOX_FLOW)
		{
			if (cove_scan_boxes(box->down, scan))
				return 1;
			continue;
		}
		for (flow = box->u.flow.head; flow; flow = flow->next)
		{
			int64_t length = flow->type == FLOW_WORD ? strlen(flow->content.text) :
				flow->type == FLOW_IMAGE ? 1 : 0;
			if (!length)
				continue;
			if (scan->requested >= 0)
			{
				if (scan->requested < scan->cursor + length)
				{
					scan->offset = scan->requested;
					scan->x = flow->x;
					scan->y = flow->y;
					return 1;
				}
			}
			else if (flow->y >= scan->start && flow->y < scan->end)
			{
				/* If the viewport starts below the final line, keep that line. */
				scan->offset = scan->cursor;
				scan->x = flow->x;
				scan->y = flow->y;
				if ((scan->vertical ? flow->x : flow->y) >= scan->target)
					return 1;
			}
			scan->cursor += length;
		}
	}
	return 0;
}

int
cove_epub_anchor(fz_context *ctx, fz_document *doc_, int *chapter, int64_t *offset, int *page, float *y)
{
	epub_document *doc;
	fz_location loc;
	fz_html *html;
	cove_anchor_scan scan = { 0 };
	if (doc_->make_bookmark != epub_make_bookmark)
		return 0;
	doc = (epub_document *)doc_;
	loc = *offset < 0 ? fz_location_from_page_number(ctx, doc_, *page) : fz_make_location(*chapter, 0);
	if (loc.chapter < 0 || loc.chapter >= doc->spine_len)
		return 0;
	html = epub_get_laid_out_html(ctx, doc, doc->spine[loc.chapter]);
	scan.requested = *offset;
	scan.offset = -1;
	scan.start = loc.page * html->page_h;
	scan.end = scan.start + html->page_h;
	scan.vertical = html->metadata.vertical;
	scan.target = scan.vertical ? *y - html->page_margin[L] : scan.start + *y - html->page_margin[T];
	if (html->page_h > 0)
		cove_scan_boxes(html->tree.root, &scan);
	if (scan.offset >= 0)
	{
		loc.page = (int)(scan.y / html->page_h);
		*y = scan.vertical ? scan.x + html->page_margin[L] : scan.y - loc.page * html->page_h + html->page_margin[T];
	}
	fz_drop_html(ctx, html);
	if (scan.offset < 0)
		return 0;
	*page = fz_page_number_from_location(ctx, doc_, loc);
	*chapter = loc.chapter;
	*offset = scan.offset;
	return 1;
}
