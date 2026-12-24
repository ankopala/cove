#include "mupdf/ucdn.h"
#include "hb.h"
#include "hb-ft.h"

/* In layout space, x advances along a column and y advances across columns.
 * Keep that space for text extraction so MuPDF retains logical reading order. */
static fz_matrix
cove_page_matrix(fz_html *html)
{
	if (html->metadata.vertical > 0)
		return fz_make_matrix(0, 1, -1, 0, html->page_h + html->page_margin[T] + html->page_margin[B], 0);
	if (html->metadata.vertical < 0)
		return fz_make_matrix(0, 1, 1, 0, 0, 0);
	return fz_identity;
}

typedef struct
{
	fz_font *font, *draw_font;
	int code, language, gid;
} cove_vertical_entry;

typedef struct
{
	fz_device super;
	cove_vertical_entry forms[128];
	int direction;
} cove_column_device;

int
cove_vertical_form(int c)
{
	switch (c)
	{
	case 0x3001: return 0xfe11;
	case 0x3002: return 0xfe12;
	case 0xff0c: return 0xfe10;
	case 0xff1a: return 0xfe13;
	case 0xff1b: return 0xfe14;
	case 0xff01: return 0xfe15;
	case 0xff1f: return 0xfe16;
	case 0xff08: return 0xfe35;
	case 0xff09: return 0xfe36;
	case 0x300c: return 0xfe41;
	case 0x300d: return 0xfe42;
	case 0x300e: return 0xfe43;
	case 0x300f: return 0xfe44;
	case 0x300a: return 0xfe3d;
	case 0x300b: return 0xfe3e;
	case 0x3010: return 0xfe3b;
	case 0x3011: return 0xfe3c;
	case 0x3008: return 0xfe3f;
	case 0x3009: return 0xfe40;
	case 0x3014: return 0xfe39;
	case 0x3015: return 0xfe3a;
	case 0x3016: return 0xfe17;
	case 0x3017: return 0xfe18;
	case 0xff3b: return 0xfe47;
	case 0xff3d: return 0xfe48;
	case 0xff5b: return 0xfe37;
	case 0xff5d: return 0xfe38;
	default: return 0;
	}
}

/* Ask the actual font for a vertical alternate, including unencoded
 * OpenType glyphs. This is a paint-only substitution: the original Unicode
 * and horizontal layout advances still drive search and selection. */
static int
cove_vertical_glyph(fz_context *ctx, cove_column_device *column, fz_font *source, int language, int c, fz_font **draw_font)
{
	cove_vertical_entry *entry;
	fz_shaper_data_t *shaper;
	FT_Face face;
	int gid = 0, form;
	if (!((c >= 0x3000 && c <= 0x30ff) || (c >= 0xff01 && c <= 0xff60) ||
		(c >= 0x2010 && c <= 0x203c) || (c >= 0x31f0 && c <= 0x31ff)))
		return 0;
	entry = column ? &column->forms[c % nelem(column->forms)] : NULL;
	if (entry && entry->font == source && entry->code == c && entry->language == language)
	{
		*draw_font = entry->draw_font;
		return entry->gid;
	}

	face = fz_font_ft_face(ctx, source);
	shaper = fz_font_shaper_data(ctx, source);
	if (face)
	{
		hb_buffer_t *buf;
		hb_font_t *font;
		hb_glyph_info_t *info;
		unsigned int count;
		char lang[8];
		fz_string_from_text_language(lang, language);
		fz_hb_lock(ctx);
		font = shaper->shaper_handle ? shaper->shaper_handle : hb_ft_font_create(face, NULL);
		buf = hb_buffer_create();
		hb_buffer_set_direction(buf, HB_DIRECTION_TTB);
		hb_buffer_set_script(buf, language == FZ_LANG_ja ? HB_SCRIPT_KATAKANA : HB_SCRIPT_HAN);
		if (language)
			hb_buffer_set_language(buf, hb_language_from_string(lang, -1));
		hb_buffer_add_utf32(buf, (const uint32_t[]){ c }, 1, 0, 1);
		hb_shape(font, buf, NULL, 0);
		info = hb_buffer_get_glyph_infos(buf, &count);
		if (count == 1)
			gid = info[0].codepoint;
		hb_buffer_destroy(buf);
		if (!shaper->shaper_handle)
			hb_font_destroy(font);
		fz_hb_unlock(ctx);
		if (gid == fz_encode_character(ctx, source, c))
			gid = 0;
	}
	form = cove_vertical_form(c);
	if (!gid && form)
		gid = fz_encode_character_with_fallback(ctx, source, form, UCDN_SCRIPT_HAN,
			language, draw_font);
	if (entry)
		*entry = (cove_vertical_entry){ source, *draw_font, c, language, gid };
	return gid;
}

static void
cove_column_text(fz_context *ctx, fz_device *dev, const fz_text *text, const fz_stroke_state *stroke,
	fz_matrix ctm, fz_colorspace *cs, const float *color, float alpha, fz_color_params params)
{
	int direction = ((cove_column_device *)dev)->direction;
	fz_text *out = fz_new_text(ctx);
	fz_try(ctx)
	{
		fz_text_span *span;
		for (span = text->head; span; span = span->next)
		{
			int i;
			for (i = 0; i < span->len; ++i)
			{
				fz_text_item item = span->items[i];
				fz_matrix m = span->trm;
				float em = -m.d;
				int c = item.ucs;
				fz_font *draw_font = span->font;
				int gid = m.a == 0 ? 0 : cove_vertical_glyph(ctx, (cove_column_device *)dev, span->font, span->language, c, &draw_font);
				m.e = item.x;
				m.f = item.y;
				/* Keep CJK upright. Latin runs follow the inline axis. */
				if (m.a != 0 && (gid || (c >= 0x2e80 && c <= 0xa4cf && c != 0x30fc) ||
					(c >= 0xac00 && c <= 0xd7af) || (c >= 0xf900 && c <= 0xfaff) ||
					(c >= 0xff01 && c <= 0xff60) || (c >= 0x20000 && c <= 0x3ffff)))
				{
					if (gid) item.gid = gid;
					m = fz_make_matrix(0, -direction * em, -m.a, 0,
						item.x + 0.88f * m.a, item.y + (direction > 0 ? 0.2f : -0.8f) * em);
				}
				/* Combined runs already have a quarter-turn matrix. */
				else if (direction < 0 && m.a != 0)
				{
					m.d = em;
					m.f -= 0.6f * em;
				}
				fz_show_glyph_aux(ctx, out, draw_font, m, item.adv, item.gid, c, item.cid,
					span->wmode, span->bidi_level, span->markup_dir, span->language);
			}
		}
		if (stroke)
			fz_stroke_text(ctx, dev->passthrough, out, stroke, ctm, cs, color, alpha, params);
		else
			fz_fill_text(ctx, dev->passthrough, out, ctm, cs, color, alpha, params);
	}
	fz_always(ctx)
		fz_drop_text(ctx, out);
	fz_catch(ctx)
		fz_rethrow(ctx);
}

static void
cove_column_fill(fz_context *ctx, fz_device *dev, const fz_text *text, fz_matrix ctm,
	fz_colorspace *cs, const float *color, float alpha, fz_color_params params)
{
	cove_column_text(ctx, dev, text, NULL, ctm, cs, color, alpha, params);
}

int
cove_is_column_device(fz_device *dev)
{
	return dev->fill_text == cove_column_fill;
}

/* Keep a local hard break searchable as a separator without giving
 * the separator a visible cell or moving the surrounding paragraph. */
static void cove_local_separator(fz_context *ctx, fz_device *dev, fz_text *text,
	fz_html_flow *node, float baseline, float em)
{
	if (node->label_break && (dev->hints & COVE_LOGICAL_TEXT))
	{
		fz_font *font = node->box->style->font;
		fz_matrix m = fz_make_matrix(em, 0, 0, -em, node->x + node->w, baseline);
		fz_show_glyph_aux(ctx, text, font, m, 0, fz_encode_character(ctx, font, ' '),
			' ', ' ', 0, 0, FZ_BIDI_LTR, node->markup_lang);
	}
}

/* Preserve source order for extraction, even when paint uses multiple
 * columns inside a single inline box. */
void
cove_show_combined(fz_context *ctx, fz_device *dev, fz_text *text, fz_html_flow *node, float page_top, float tail_gap)
{
	const char *s = node->content.text;
	fz_font *font = node->box->style->font;
	float em = node->box->s.layout.em;
	float baseline = cove_text_baseline(node) - page_top;
	float width;
	fz_matrix m;
	if (node->vertical_label)
	{
		cove_label_grid grid = cove_measure_label(node);
		const char *fonts = node->label_fonts ? s + strlen(s) + 1 : NULL;
		float advance = node->w / grid.count;
		int i = 0, col = 0, c, previous = 0;
		float top = baseline - (0.3f + grid.rows * 0.5f) * em;
		while (*s)
		{
			fz_font *face;
			int gid, rune, alternate, mark;
			float x, y;
			if (fonts)
				memcpy(&font, fonts + i * sizeof(font), sizeof(font));
			rune = cove_label_cell(&s, &c, &mark);
			/* A typographic apostrophe within an English word is not a
			 * Japanese closing quotation mark. */
			if (!(rune == 0x2019 && cove_ascii_word_char(previous) && cove_ascii_word_char(*s)))
				rune = cove_label_rune(rune);
			previous = c;
			gid = fz_encode_character_with_fallback(ctx, font, rune, UCDN_SCRIPT_HAN, node->markup_lang, &face);
			if (dev->hints & COVE_LOGICAL_TEXT)
			{
				/* Equal logical cells also work with proportional embedded fonts. */
				m = fz_make_matrix(advance, 0, 0, -em, node->x + i * advance, baseline);
				fz_show_glyph_aux(ctx, text, face, m, 1, gid, c, c, 0, 0, FZ_BIDI_LTR, node->markup_lang);
				if (mark)
					fz_show_glyph_aux(ctx, text, face, m, 0, -1, mark, mark, 0, 0, FZ_BIDI_LTR, node->markup_lang);
				++i;
				continue;
			}
			if (i == grid.start[col+1])
				++col;
			x = node->x + node->column_shift * em + (node->vertical_label > 0 ? grid.columns - 1 - col : col) * em;
			y = top + (i - grid.start[col]) * em;
			alternate = cove_vertical_glyph(ctx, NULL, face, node->markup_lang, rune, &face);
			if (alternate)
				gid = alternate;
			if (rune < 128 && gid >= 0)
			{
				float w = fz_advance_glyph(ctx, face, gid, 0);
				float scale = em / fz_max(1, w);
				m = fz_make_matrix(scale, 0, 0, -em, x + (em - w * scale) / 2, y + 0.82f * em);
			}
			else if (!alternate && rune == 0x30fc)
				m = fz_make_matrix(0, em, em, 0, x + 0.2f * em, y);
			else
				m = fz_make_matrix(em, 0, 0, -em, x, y + 0.88f * em);
			fz_show_glyph(ctx, text, face, m, gid, c, 0, 0, FZ_BIDI_LTR, node->markup_lang);
			++i;
		}
		cove_local_separator(ctx, dev, text, node, baseline, em);
		return;
	}
	width = cove_horizontal_text(ctx, node, NULL, fz_identity, !cove_is_column_device(dev));
	if (width <= 0)
		return;
	if (cove_is_column_device(dev))
	{
		int direction = ((cove_column_device *)dev)->direction;
		float scale = node->horizontal_run ? em : em / fz_max(1, width);
		float inset = (em - scale * width) / 2;
		m = fz_make_matrix(0, -direction * scale, -em, 0,
			node->x + 0.88f * em, baseline + (direction > 0 ? 0.2f : -0.8f) * em - direction * inset);
	}
	else
		m = fz_make_matrix((node->w + tail_gap) / width, 0, 0, -em, node->x, baseline);
	cove_horizontal_text(ctx, node, text, m, !cove_is_column_device(dev));
	cove_local_separator(ctx, dev, text, node, baseline, em);
}

static void
cove_column_image(fz_context *ctx, fz_device *dev, fz_image *image, fz_matrix ctm,
	float alpha, fz_color_params params)
{
	fz_matrix upright = ((cove_column_device *)dev)->direction > 0 ?
		fz_make_matrix(0, -1, 1, 0, 0, 1) : fz_make_matrix(0, 1, 1, 0, 0, 0);
	fz_fill_image(ctx, dev->passthrough, image, fz_concat(upright, ctm), alpha, params);
}

static void
cove_draw_vertical(fz_context *ctx, epub_page *page, fz_device *dev, fz_matrix ctm)
{
	cove_column_device *column = fz_new_derived_passthrough_device(ctx, dev, cove_column_device);
	column->direction = page->html->metadata.vertical;
	column->super.close_device = NULL; /* The caller owns the target device. */
	column->super.fill_image = cove_column_image;
	column->super.fill_text = cove_column_fill;
	column->super.stroke_text = cove_column_text;
	fz_try(ctx)
		fz_draw_html(ctx, &column->super, fz_concat(cove_page_matrix(page->html), ctm), page->html, page->number);
	fz_always(ctx)
		fz_drop_device(ctx, &column->super);
	fz_catch(ctx)
		fz_rethrow(ctx);
}

fz_stext_page *
cove_page_text(fz_context *ctx, fz_page *page_, fz_matrix *to_page)
{
	epub_page *page;
	fz_stext_page *text;
	fz_device *dev = NULL;
	*to_page = fz_identity;
	if (page_->run_page_contents != epub_run_page)
		return fz_new_stext_page_from_page(ctx, page_, NULL);
	page = (epub_page *)page_;
	if (!page->html->metadata.vertical && !page->html->metadata.has_vertical_label)
		return fz_new_stext_page_from_page(ctx, page_, NULL);
	*to_page = cove_page_matrix(page->html);
	text = fz_new_stext_page(ctx, fz_transform_rect(fz_bound_page(ctx, page_), fz_invert_matrix(*to_page)));
	fz_var(dev);
	fz_try(ctx)
	{
		dev = fz_new_stext_device(ctx, text, NULL);
		fz_enable_device_hints(ctx, dev, COVE_LOGICAL_TEXT);
		fz_draw_html(ctx, dev, fz_identity, page->html, page->number);
		fz_close_device(ctx, dev);
	}
	fz_always(ctx)
		fz_drop_device(ctx, dev);
	fz_catch(ctx)
	{
		fz_drop_stext_page(ctx, text);
		fz_rethrow(ctx);
	}
	return text;
}

/* Logical extraction fits the entire label into its inline advance. Map
 * ranges back to painted cells, and pointer locations in the other direction.
 * The map and the scratch buffer live only as long as this text page. */
typedef struct cove_label
{
	struct cove_label *next;
	float x, paint_x, baseline, top, em, width;
	cove_label_grid grid;
	int right_first;
} cove_label;

typedef struct
{
	cove_label *head;
	fz_quad *scratch;
	int capacity;
} cove_labels;

static void
cove_label_boxes(fz_context *ctx, fz_html_box *box, cove_labels *map, fz_pool *pool,
	float top, float bottom, float left, float margin)
{
	for (; box; box = box->next)
	{
		fz_html_flow *flow;
		if (box->type != BOX_FLOW)
		{
			cove_label_boxes(ctx, box->down, map, pool, top, bottom, left, margin);
			continue;
		}
		if (box->s.layout.b < top || box->s.layout.y >= bottom)
			continue;
		for (flow = box->u.flow.head; flow; flow = flow->next)
		{
			cove_label *label;
			if (!flow->vertical_label || flow->y < top || flow->y >= bottom || flow->w <= 0)
				continue;
			label = fz_pool_alloc_struct(ctx, pool, cove_label);
			label->next = map->head;
			map->head = label;
			label->x = flow->x + left;
			label->paint_x = label->x + flow->column_shift * flow->box->s.layout.em;
			label->baseline = cove_text_baseline(flow) - top + margin;
			label->em = flow->box->s.layout.em;
			label->width = flow->w;
			label->grid = cove_measure_label(flow);
			label->right_first = flow->vertical_label > 0;
			label->top = label->baseline - (0.3f + label->grid.rows * 0.5f) * label->em;
			map->capacity += label->grid.count + 1;
		}
	}
}

/* MuPDF gives a nonspacing mark a zero-width quad at the preceding
 * character's end. Its nearest-edge selection then stops before the mark.
 * Share the logical advance between both code points on the selection
 * page only. Pointer positions snap to whole cells in cove_label_point. */
static void
cove_label_selection_edges(fz_stext_page *text, cove_labels *map)
{
	fz_stext_block *block;
	for (block = text->first_block; block; block = block->next)
	{
		fz_stext_line *line;
		if (block->type != FZ_STEXT_BLOCK_TEXT)
			continue;
		for (line = block->u.t.first_line; line; line = line->next)
		{
			fz_stext_char *base;
			for (base = line->first_char; base && base->next; base = base->next)
			{
				fz_stext_char *mark = base->next;
				cove_label *l;
				uint32_t composed;
				if ((mark->c != 0x3099 && mark->c != 0x309a) ||
					!ucdn_compose(&composed, base->c, mark->c))
					continue;
				for (l = map->head; l; l = l->next)
				{
					float mid = (base->quad.ul.x + base->quad.ur.x) * 0.5f;
					if (fabsf(base->origin.y - l->baseline) > 0.01f || mid <= l->x || mid >= l->x + l->width)
						continue;
					mark->quad = base->quad;
					base->quad.ur.x = base->quad.lr.x = mark->quad.ul.x = mark->quad.ll.x = mid;
					break;
				}
			}
		}
	}
}

cove_labels *
cove_page_labels(fz_context *ctx, fz_page *page_, fz_stext_page *text, int selecting)
{
	epub_page *page;
	cove_labels *map;
	fz_html *html;
	float top;
	if (page_->run_page_contents != epub_run_page)
		return NULL;
	page = (epub_page *)page_;
	html = page->html;
	if (!html->metadata.has_vertical_label)
		return NULL;
	top = page->number * html->page_h;
	map = fz_pool_alloc_struct(ctx, text->pool, cove_labels);
	map->capacity = 1;
	cove_label_boxes(ctx, html->tree.root, map, text->pool, top, top + html->page_h,
		html->page_margin[L], html->page_margin[T]);
	if (!map->head)
		return NULL;
	if (selecting)
		cove_label_selection_edges(text, map);
	map->scratch = fz_pool_alloc(ctx, text->pool, sizeof(fz_quad) * map->capacity);
	return map;
}

fz_point
cove_label_point(cove_labels *map, fz_point p)
{
	cove_label *l;
	for (l = map->head; l; l = l->next)
	{
		float row = (p.y - l->top) / l->em;
		float x = p.x - l->paint_x;
		int col;
		/* The two outer edges are also endpoints of adjacent horizontal words. */
		if (x <= 0.01f || x >= l->width - 0.01f || row < -0.01f || row > l->grid.rows + 0.01f)
			continue;
		col = fz_mini((int)(x / l->em), l->grid.columns - 1);
		if (l->right_first)
			col = l->grid.columns - 1 - col;
		row = fz_clamp(l->grid.start[col] + roundf(row), l->grid.start[col], l->grid.start[col+1]);
		return fz_make_point(l->x + l->width * row / l->grid.count,
			l->baseline - 0.3f * l->em);
	}
	return p;
}

int
cove_label_quads(cove_labels *map, fz_quad q, fz_quad **out)
{
	int n = 0;
	*out = map->scratch;
	/* A single search rectangle can cover neighboring text and labels. */
	while (q.ul.x < q.ur.x)
	{
		cove_label *l, *first = NULL;
		for (l = map->head; l; l = l->next)
			if (l->baseline >= q.ul.y && l->baseline <= q.ll.y &&
				l->x + l->width > q.ul.x + 0.01f && l->x < q.ur.x - 0.01f &&
				(!first || l->x < first->x))
				first = l;
		if (!first)
			break;
		l = first;
		if (q.ul.x < l->x - 0.01f)
		{
			fz_quad prefix = q;
			prefix.ur.x = prefix.lr.x = l->x;
			map->scratch[n++] = prefix;
		}
		{
			int i = (int)roundf(fz_clamp((q.ul.x - l->x) / l->width, 0, 1) * l->grid.count);
			int end = (int)roundf(fz_clamp((q.ur.x - l->x) / l->width, 0, 1) * l->grid.count);
			int col;
			for (col = 0; col < l->grid.columns && i < end; ++col)
			{
				int stop = fz_mini(end, l->grid.start[col+1]);
				float x = l->paint_x + (l->right_first ? l->width - (col + 1) * l->em : col * l->em);
				float y = l->top + (i - l->grid.start[col]) * l->em;
				float bottom = y + (stop - i) * l->em;
				if (stop <= i)
					continue;
				map->scratch[n++] = fz_make_quad(x, y, x, bottom, x + l->em, y, x + l->em, bottom);
				i = stop;
			}
		}
		q.ul.x = q.ll.x = l->x + l->width;
	}
	if (!n || q.ul.x < q.ur.x - 0.01f)
		map->scratch[n++] = q;
	return n;
}
