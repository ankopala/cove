/* Keep the media element's original box for links and fragment targets.
 * Only fetch poster images through the normal book image loader. */
static void cove_static_media(fz_context *ctx, struct genstate *g, fz_html_box *box,
	fz_xml *node, fz_css_style *style)
{
	int video = fz_xml_is_tag(node, "video");
	const char *poster = video ? fz_xml_att(node, "poster") : NULL;
	const char *label = fz_xml_att(node, "aria-label");
	fz_css_style child = *style;
	fz_xml *it;
	child.font_size = (fz_css_number){1, N_SCALE};
	child.float_side = 0;
	if (poster && *poster)
	{
		fz_image *img = load_html_image(ctx, g->zip, g->base_uri, poster);
		if (img)
		{
			gen2_image_common(ctx, g, box, NULL, img, DIS_INLINE, &child);
			return;
		}
	}

	/* Author-provided children are rendered normally by gen2_children. */
	for (it = fz_xml_down(node); it; it = fz_xml_next(it))
	{
		const char *text = fz_xml_text(it);
		if (text && is_all_white(text))
			continue;
		if (!fz_xml_is_tag(it, "source") && !fz_xml_is_tag(it, "track") && !fz_xml_is_tag(it, "script"))
			return;
	}
	if (!label || is_all_white(label))
		label = fz_xml_att(node, "title");
	if (label && !is_all_white(label))
		gen2_pseudo_content(ctx, g, box, label, &child);
	gen2_pseudo_content(ctx, g, box, video ? " [Video unavailable]" : " [Audio unavailable]", &child);
}

static int cove_has_static_content(fz_html_box *box)
{
	for (; box; box = box->next)
	{
		if (box->background)
			return 1;
		if (box->type == BOX_FLOW)
		{
			fz_html_flow *flow;
			for (flow = box->u.flow.head; flow; flow = flow->next)
				if (flow->type == FLOW_WORD || flow->type == FLOW_IMAGE)
					return 1;
		}
		else if (cove_has_static_content(box->down))
			return 1;
	}
	return 0;
}
