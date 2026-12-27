/* Only pre-paginated EPUB chapters use a numeric viewport as a canvas.
 * Keep both axes together: device-width and incomplete metadata must reflow. */
static int cove_valid_canvas(float width, float height)
{
	/* MuPDF enforces a 72-unit minimum. Bound the drawable area too. */
	return width >= 72 && height >= 72 && width <= 16384 && height <= 16384 && width * height <= 32000000;
}

/* Generated image chapters contain a single image inside the first flow.
 * Scalable images use MuPDF's nominal 96 dpi, raster dimensions are CSS pixels. */
static void cove_image_viewport(fz_html_box *box, float *w, float *h)
{
	fz_html_flow *flow;
	while (box && box->type != BOX_FLOW)
		box = box->down;
	if (!box) return;
	for (flow = box->u.flow.head; flow; flow = flow->next)
	{
		if (flow->type == FLOW_IMAGE)
		{
			fz_image *image = flow->content.image;
			float scale = image->scalable ? .75f : 1;
			float width = ceilf(image->w * scale), height = ceilf(image->h * scale);
			if (cove_valid_canvas(width, height))
			{
				*w = width;
				*h = height;
			}
			break;
		}
	}
}

static void cove_fixed_viewport(fz_xml *root, float *w, float *h)
{
	fz_xml *head = fz_xml_find_down(fz_xml_find(root, "html"), "head");
	fz_xml *meta;
	for (meta = fz_xml_find_down(head, "meta"); meta; meta = fz_xml_find_next(meta, "meta"))
	{
		const char *name = fz_xml_att(meta, "name");
		const char *p = fz_xml_att(meta, "content");
		const char *spaces = " \t\r\n";
		const char *seps = " \t\r\n,;";
		float width = 0, height = 0;
		if (!name || fz_strcasecmp(name, "viewport") || !p)
			continue;
		while (*p)
		{
			const char *key;
			size_t len;
			char *end;
			float value;
			p += strspn(p, seps);
			key = p;
			len = strcspn(p, " \t\r\n,;=");
			p += len;
			p += strspn(p, spaces);
			if (*p != '=')
				continue;
			++p;
			p += strspn(p, spaces);
			value = fz_strtof(p, &end);
			if (end == p || (*end && !strchr(seps, *end)))
			{
				p += strcspn(p, seps);
				continue;
			}
			p = end;
			if (len == 5 && !fz_strncasecmp(key, "width", len))
				width = value;
			if (len == 6 && !fz_strncasecmp(key, "height", len))
				height = value;
		}
		if (cove_valid_canvas(width, height))
		{
			*w = width;
			*h = height;
			return;
		}
	}
}
