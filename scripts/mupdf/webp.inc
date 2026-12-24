// Keep compressed pages in MuPDF's normal cache. Only rasterize on demand.
#include <ImageIO/ImageIO.h>
#include <CoreGraphics/CoreGraphics.h>

enum { COVE_IMAGE_WEBP = FZ_IMAGE_PSD + 1 };

static CGImageRef
cove_webp_frame(fz_context *ctx, const unsigned char *bytes, size_t len)
{
	CFDataRef data = CFDataCreateWithBytesNoCopy(NULL, bytes, len, kCFAllocatorNull);
	CGImageSourceRef source = data ? CGImageSourceCreateWithData(data, NULL) : NULL;
	CGImageRef frame = source ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
	if (source) CFRelease(source);
	if (data) CFRelease(data);
	if (!frame)
		fz_throw(ctx, FZ_ERROR_FORMAT, "cannot read WebP image");
	return frame;
}

// Drawing a series of large WebP frames through CGContextDrawImage can
// retain a decoded copy per page. Read compatible RGBX rows directly.
// Keep Core Graphics conversion for transparency and other color profiles.
static int
cove_copy_webp_rgbx(CGImageRef frame, CGColorSpaceRef rgb, fz_pixmap *pix)
{
	size_t stride = CGImageGetBytesPerRow(frame);
	size_t row_bytes = (size_t)pix->w * 4;
	CGBitmapInfo info = CGImageGetBitmapInfo(frame);
	CGDataProviderRef provider = CGImageGetDataProvider(frame);
	CFDataRef data;
	const UInt8 *src;
	size_t x;
	int y;

	if (!provider || !CGImageGetColorSpace(frame) ||
		!CFEqual(CGImageGetColorSpace(frame), rgb) || CGImageGetDecode(frame) ||
		CGImageGetBitsPerComponent(frame) != 8 || CGImageGetBitsPerPixel(frame) != 32 ||
		(info != kCGImageAlphaNoneSkipLast &&
		 info != (kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big)) ||
		stride < row_bytes || !stride)
		return 0;

	data = CGDataProviderCopyData(provider);
	if (!data)
		return 0;
	if ((size_t)CFDataGetLength(data) / stride < (size_t)pix->h)
	{
		CFRelease(data);
		return 0;
	}
	src = CFDataGetBytePtr(data);
	for (y = 0; y < pix->h; ++y)
	{
		unsigned char *dst = pix->samples + y * pix->stride;
		const UInt8 *row = src + y * stride;
		for (x = 0; x < row_bytes; x += 4)
		{
			memcpy(dst + x, row + x, 3);
			dst[x + 3] = 255;
		}
	}
	CFRelease(data);
	return 1;
}

static fz_pixmap *
cove_load_webp(fz_context *ctx, const unsigned char *bytes, size_t len)
{
	CGImageRef frame = cove_webp_frame(ctx, bytes, len);
	int w = (int)CGImageGetWidth(frame), h = (int)CGImageGetHeight(frame);
	fz_pixmap *pix = NULL;
	CGColorSpaceRef rgb = NULL;
	fz_var(rgb);
	fz_var(pix);
	fz_try(ctx)
	{
		CGContextRef bitmap;
		pix = fz_new_pixmap(ctx, fz_device_rgb(ctx), w, h, NULL, 1);
		rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
		if (!rgb)
			fz_throw(ctx, FZ_ERROR_SYSTEM, "cannot create WebP color space");
		if (!cove_copy_webp_rgbx(frame, rgb, pix))
		{
			fz_clear_pixmap(ctx, pix);
			bitmap = CGBitmapContextCreate(pix->samples, w, h, 8, pix->stride, rgb,
				kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
			if (!bitmap)
				fz_throw(ctx, FZ_ERROR_SYSTEM, "cannot create WebP bitmap");
			CGContextSetBlendMode(bitmap, kCGBlendModeCopy);
			CGContextDrawImage(bitmap, CGRectMake(0, 0, w, h), frame);
			CGContextRelease(bitmap);
		}
	}
	fz_always(ctx)
	{
		if (rgb) CGColorSpaceRelease(rgb);
		CGImageRelease(frame);
	}
	fz_catch(ctx)
	{
		fz_drop_pixmap(ctx, pix);
		fz_rethrow(ctx);
	}
	return pix;
}
