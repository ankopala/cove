/* Presentation MathML. Coordinates are relative to each expression's baseline.
 * Use image flow for wrapping and scaling, replay text directly for search. */
typedef struct math_part
{
	struct math_part *child, *next;
	float x, y, w, up, down, em, padding;
	const char *text;
	int fraction, radical;
} math_part;

static math_part *math_measure(fz_context *ctx, fz_pool *pool, fz_font *font,
	fz_xml *node, float em, int depth, int *budget)
{
	const char *tag = fz_xml_tag(node);
	math_part *p, *a, *b, **tail;
	fz_xml *it;
	int n = 0, scripts, semantics;
	if (!tag || depth > 24 || --*budget < 0)
		return NULL;
	p = fz_pool_alloc(ctx, pool, sizeof(*p));
	p->em = em;
	if (!strcmp(tag, "mi") || !strcmp(tag, "mn") || !strcmp(tag, "mo") || !strcmp(tag, "mtext"))
	{
		p->padding = (!strcmp(tag, "mo") ? .14f : .04f) * em;
		it = fz_xml_down(node);
		if (!it || fz_xml_next(it) || !(p->text = fz_xml_text(it)) || strlen(p->text) > 4096)
			return NULL;
		p->w = fz_measure_string(ctx, font, fz_scale(em, -em), p->text, 0, 0,
			FZ_BIDI_NEUTRAL, FZ_LANG_UNSET).e + 2 * p->padding;
		p->up = .8f * em;
		p->down = .24f * em;
		return p;
	}

	p->fraction = !strcmp(tag, "mfrac");
	p->radical = !strcmp(tag, "msqrt");
	scripts = !strcmp(tag, "msub") || !strcmp(tag, "msup") || !strcmp(tag, "msubsup");
	semantics = !strcmp(tag, "semantics");
	if (!scripts && !p->fraction && !p->radical && !semantics && strcmp(tag, "math") && strcmp(tag, "mrow"))
		return NULL;

	tail = &p->child;
	for (it = fz_xml_down(node); it; it = fz_xml_next(it))
	{
		float scale = scripts && n ? .68f : p->fraction ? .85f : 1;
		if (!fz_xml_tag(it))
		{
			const char *s = fz_xml_text(it);
			if (s && s[strspn(s, " \t\r\n")]) return NULL;
			continue;
		}
		*tail = math_measure(ctx, pool, font, it, fz_max(10, em * scale), depth + 1, budget);
		if (!*tail) return NULL;
		tail = &(*tail)->next;
		++n;
		if (semantics) break; /* annotations duplicate the visible expression */
	}
	if (!n || (p->fraction && n != 2) || (scripts && n != (!strcmp(tag, "msubsup") ? 3 : 2)))
		return NULL;
	a = p->child;
	b = a->next;
	if (p->fraction)
	{
		p->w = fz_max(a->w, b->w) + .3f * em;
		a->x = (p->w - a->w) / 2;
		b->x = (p->w - b->w) / 2;
		a->y = -.41f * em - a->down;
		b->y = -.09f * em + b->up;
	}
	else if (scripts)
	{
		p->w = a->w;
		for (; b; b = b->next)
		{
			b->x = a->w;
			b->y = b->next || !strcmp(tag, "msub") ?
				fz_max(a->down, b->up - .17f * em) : -fz_max(.55f * a->up, b->down + .3f * em);
			p->w = fz_max(p->w, b->x + b->w);
		}
	}
	else
	{
		if (p->radical) p->w = .65f * em;
		for (; a; a = a->next)
		{
			a->x = p->w;
			p->w += a->w;
		}
	}
	for (a = p->child; a; a = a->next)
	{
		p->up = fz_max(p->up, a->up - a->y);
		p->down = fz_max(p->down, a->down + a->y);
	}
	if (p->radical) p->up += .15f * em;
	return p;
}

static void math_draw(fz_context *ctx, math_part *p, fz_text *text, fz_path *path,
	fz_font *font, float x, float y)
{
	float e = p->em;
	math_part *a;
	x += p->x;
	y += p->y;
	if (p->text)
	{
		fz_show_string(ctx, text, font, fz_make_matrix(e, 0, 0, -e, x + p->padding, y),
			p->text, 0, 0, FZ_BIDI_NEUTRAL, FZ_LANG_UNSET);
	}
	if (p->fraction)
		fz_rectto(ctx, path, x, y - .28f*e, x + p->w, y - .22f*e);
	if (p->radical)
	{
		float top = y - p->up, bottom = y + p->down;
		fz_moveto(ctx, path, x, y - .3f*e);
		fz_lineto(ctx, path, x + .16f*e, y - .4f*e);
		fz_lineto(ctx, path, x + .32f*e, bottom - .22f*e);
		fz_lineto(ctx, path, x + .56f*e, top);
		fz_lineto(ctx, path, x + p->w, top);
		fz_lineto(ctx, path, x + p->w, top + .055f*e);
		fz_lineto(ctx, path, x + .6f*e, top + .055f*e);
		fz_lineto(ctx, path, x + .33f*e, bottom);
		fz_lineto(ctx, path, x + .27f*e, bottom);
		fz_lineto(ctx, path, x + .12f*e, y - .31f*e);
		fz_closepath(ctx, path);
	}
	for (a = p->child; a; a = a->next)
		math_draw(ctx, a, text, path, font, x, y);
}

static int cove_math(fz_context *ctx, struct genstate *g, fz_html_box *root,
	fz_xml *node, int display, fz_css_style *style)
{
	fz_device *dev = NULL;
	fz_text *text = NULL;
	fz_path *path = NULL;
	fz_pool *pool = fz_new_pool(ctx);
	int budget = 512, done = 0;
	fz_var(dev);
	fz_var(text);
	fz_var(path);
	fz_try(ctx)
	{
		math_part *p = math_measure(ctx, pool, style->font, node, 32, 0, &budget);
		if (p && p->w > 0 && p->w < 32768)
		{
			float rgb[] = { style->color.r / 255.f, style->color.g / 255.f, style->color.b / 255.f };
			fz_html_box *box;
			cove_math_info *m = fz_pool_alloc(ctx, g->pool, sizeof(*m));
			m->width = p->w + 4;
			m->height = p->up + p->down + 4;
			m->baseline = p->up + 2;
			if (display == DIS_BLOCK || fz_xml_att_eq(node, "display", "block"))
			{
				style->text_align = TA_CENTER;
				root = gen2_block(ctx, g, root, node, style);
			}
			root = find_inline_context(ctx, g, root);
			style->width = (fz_css_number){m->width / 32, N_SCALE};
			style->height.unit = N_AUTO;
			box = new_box(ctx, g, node, BOX_INLINE, style);
			append_box(ctx, root, box);
			box->math = m;
			m->list = fz_new_display_list(ctx, fz_make_rect(0, 0, m->width, m->height));
			dev = fz_new_list_device(ctx, m->list);
			text = fz_new_text(ctx);
			path = fz_new_path(ctx);
			math_draw(ctx, p, text, path, style->font, 2, m->baseline);
			fz_fill_path(ctx, dev, path, 0, fz_identity, fz_device_rgb(ctx), rgb,
				style->color.a / 255.f, fz_default_color_params);
			fz_fill_text(ctx, dev, text, fz_identity, fz_device_rgb(ctx), rgb,
				style->color.a / 255.f, fz_default_color_params);
			fz_close_device(ctx, dev);
			generate_image(ctx, box, fz_new_image_from_display_list(ctx, m->width, m->height, m->list), g);
			done = 1;
		}
	}
	fz_always(ctx)
	{
		fz_drop_path(ctx, path);
		fz_drop_text(ctx, text);
		fz_drop_device(ctx, dev);
		fz_drop_pool(ctx, pool);
	}
	fz_catch(ctx)
		fz_rethrow(ctx);
	return done;
}
