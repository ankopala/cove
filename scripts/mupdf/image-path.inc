// The archive base is already decoded. Split URL syntax before decoding the
// reference so that %23 and %3F can still be part of an entry name.
static void
cove_image_path(fz_context *ctx, char *path, size_t capacity, const char *base_uri, const char *src)
{
	size_t n = strcspn(src, "?#");
	size_t base = strlen(base_uri);
	if (!n || base >= capacity - 1 || n >= capacity - base - 1)
		fz_throw(ctx, FZ_ERROR_FORMAT, "invalid image path");
	memcpy(path, base_uri, base);
	path[base++] = '/';
	memcpy(path + base, src, n);
	path[base + n] = 0;
	fz_urldecode(path + base);
	fz_cleanname(path);
}
