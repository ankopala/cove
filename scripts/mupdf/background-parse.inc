// Copy the computed values: the stylesheet pool is temporary.
static fz_css_number cove_position(fz_css_value *v)
{
	fz_css_number n = {50, N_PERCENT};
	if (!v) return n;
	if (!strcmp(v->data, "left") || !strcmp(v->data, "top")) n.value = 0;
	else if (!strcmp(v->data, "right") || !strcmp(v->data, "bottom")) n.value = 100;
	else if (v->type == CSS_PERCENT || v->type == CSS_LENGTH || v->type == CSS_NUMBER)
		n = cove_bg_number(v);
	return n;
}

static void
cove_load_background(fz_context *ctx, struct genstate *g, fz_html_box *box, fz_css_match *match)
{
	fz_css_value *src = match->value[PRO_BG_IMAGE];
	fz_css_value *p = match->value[PRO_BG_POSITION];
	fz_css_value *size = match->value[PRO_BG_SIZE];
	fz_css_value *repeat = match->value[PRO_BG_REPEAT];
	cove_background *bg;
	char dir[2048];
	const char *base = g->base_uri;
	if (!src || src->type != CSS_URI || !g->zip || !*src->data)
		return;
	if (src->source_file)
	{
		fz_dirname(dir, src->source_file, sizeof dir);
		base = dir;
	}
	bg = fz_pool_alloc(ctx, g->pool, sizeof *bg);
	bg->image = load_html_image(ctx, g->zip, base, src->data);
	if (!bg->image) return;
	box->background = bg;
	bg->repeat_x = !repeat || !strcmp(repeat->data, "repeat") || !strcmp(repeat->data, "repeat-x");
	bg->repeat_y = !repeat || !strcmp(repeat->data, "repeat") || !strcmp(repeat->data, "repeat-y");
	bg->fit = !size ? 0 : !strcmp(size->data, "cover") ? 1 : !strcmp(size->data, "contain") ? 2 : 0;
	bg->w = cove_bg_number(size);
	bg->h = cove_bg_number(size ? size->next : NULL);
	if (p)
	{
		int reverse = !strcmp(p->data, "top") || !strcmp(p->data, "bottom") ||
			(p->next && (!strcmp(p->next->data, "left") || !strcmp(p->next->data, "right")));
		bg->x = cove_position(reverse ? p->next : p);
		bg->y = cove_position(reverse ? p : p->next);
	}
}
