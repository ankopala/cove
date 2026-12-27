// Keep the origin on the whole block so pagination does not restart the pattern.
static void
cove_draw_background(fz_context *ctx, fz_device *dev, fz_matrix ctm, fz_html_box *box,
	float x0, float y0, float x1, float y1, float page_top, float page_bot)
{
	cove_background *bg = box->background;
	float bw = x1 - x0, bh = y1 - y0, em = box->s.layout.em;
	float iw = bg->image->w * 0.75f, ih = bg->image->h * 0.75f;
	float w, h, x, y;
	fz_matrix image;
	fz_rect clip, area;
	fz_path *path;
	int tile;
	if (bw <= 0 || bh <= 0 || iw <= 0 || ih <= 0) return;
	if (bg->fit)
	{
		float s = bg->fit == 1 ? fz_max(bw/iw, bh/ih) : fz_min(bw/iw, bh/ih);
		w = iw * s;
		h = ih * s;
	}
	else
	{
		w = fz_from_css_number(bg->w, em, bw, iw);
		h = fz_from_css_number(bg->h, em, bh, ih);
		if (bg->w.unit == N_AUTO) w = h * iw / ih;
		if (bg->h.unit == N_AUTO) h = w * ih / iw;
	}
	if (!(w > 0 && h > 0) || !isfinite(w) || !isfinite(h)) return;
	x = x0 + fz_from_css_number(bg->x, em, bw - w, 0);
	y = y0 + fz_from_css_number(bg->y, em, bh - h, 0) - page_top;
	if (!isfinite(x) || !isfinite(y)) return;
	clip = fz_make_rect(x0, fz_max(0, y0-page_top), x1, fz_min(page_bot,y1)-page_top);
	if (!bg->repeat_x) { clip.x0 = fz_max(clip.x0, x); clip.x1 = fz_min(clip.x1, x+w); }
	if (!bg->repeat_y) { clip.y0 = fz_max(clip.y0, y); clip.y1 = fz_min(clip.y1, y+h); }
	if (fz_is_empty_rect(clip)) return;
	tile = (bg->repeat_x && (x > clip.x0 || x+w < clip.x1)) ||
		(bg->repeat_y && (y > clip.y0 || y+h < clip.y1));
	image = fz_pre_translate(ctm, x, y);
	area = fz_make_rect(clip.x0-x, clip.y0-y, clip.x1-x, clip.y1-y);
	path = fz_new_path(ctx);
	fz_try(ctx)
	{
		fz_rectto(ctx, path, clip.x0, clip.y0, clip.x1, clip.y1);
		fz_clip_path(ctx, dev, path, 0, ctm, fz_infinite_rect);
		if (tile)
			fz_begin_tile(ctx, dev, area, fz_make_rect(0,0,w,h), w, h, image);
		fz_fill_image(ctx, dev, bg->image, fz_pre_scale(image, w, h), 1, fz_default_color_params);
		if (tile)
			fz_end_tile(ctx, dev);
		fz_pop_clip(ctx, dev);
	}
	fz_always(ctx)
		fz_drop_path(ctx, path);
	fz_catch(ctx)
		fz_rethrow(ctx);
}
