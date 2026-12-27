/* OPF fallbacks are identifiers, not paths. Only follow them for resources
 * that cannot be displayed directly. Stop on missing targets and cycles. */
static int cove_media_item(fz_xml *item)
{
	const char *type = fz_xml_att(item, "media-type");
	return type && (!fz_strncasecmp(type, "audio/", 6) || !fz_strncasecmp(type, "video/", 6) ||
		!fz_strcasecmp(type, "application/smil+xml") || !fz_strcasecmp(type, "application/javascript") ||
		!fz_strcasecmp(type, "text/javascript"));
}

static int cove_spine_fallback(fz_context *ctx, fz_archive *zip, char *path, int n, fz_xml *manifest, const char *base_uri, const char *id)
{
	int depth;
	fz_xml *item = fz_xml_find_down_match(manifest, "item", "id", id);
	if (!cove_media_item(item))
		return 0;
	for (depth = 0; depth < 16; depth++)
	{
		const char *next = fz_xml_att(item, "fallback");
		if (!next || !*next) break;
		item = fz_xml_find_down_match(manifest, "item", "id", next);
		if (!item) break;
		if (!cove_media_item(item))
		{
			const char *type = fz_xml_att(item, "media-type");
			if (type && (!strcmp(type, "application/xhtml+xml") || !strcmp(type, "text/html") ||
				!strcmp(type, "image/svg+xml") || !strcmp(type, "image/png") ||
				!strcmp(type, "image/jpeg") || !strcmp(type, "image/webp") || !strcmp(type, "image/gif")))
				return !path_from_idref(path, manifest, base_uri, next, n) || !fz_has_archive_entry(ctx, zip, path);
		}
	}
	return 1;
}

static void cove_manifest_features(epub_document *doc, fz_xml *manifest)
{
	fz_xml *item;
	for (item = fz_xml_find_down(manifest, "item"); item; item = fz_xml_find_next(item, "item"))
	{
		const char *type = fz_xml_att(item, "media-type");
		if (type && (!fz_strncasecmp(type, "audio/", 6) || !fz_strncasecmp(type, "video/", 6)))
			doc->media = 1;
		if (fz_xml_att(item, "media-overlay"))
			doc->overlays = 1;
		if (epub_has_token(fz_xml_att(item, "properties"), "scripted"))
			doc->scripted = 1;
	}
}

void cove_epub_notice(fz_document *doc_, char *out, size_t size)
{
	epub_document *doc = (epub_document *)doc_;
	if (doc_->make_bookmark != epub_make_bookmark)
		return;
	if (doc->media)
		fz_strlcat(out, "Audio and video playback is unavailable. ", size);
	if (doc->overlays)
		fz_strlcat(out, "Synchronized narration is unavailable. ", size);
	if (doc->scripted)
		fz_strlcat(out, "Scripts are disabled. ", size);
	if (doc->protected_chapters)
		fz_strlcat(out, "Some chapters are protected and cannot be displayed.", size);
}
