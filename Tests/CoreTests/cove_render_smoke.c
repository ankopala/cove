#include <mupdf/fitz.h>

#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv)
{
    if (argc != 3) {
        fprintf(stderr, "Usage: %s input.pdf output.png\n", argv[0]);
        return EXIT_FAILURE;
    }

    const char *inputPath = argv[1];
    const char *outputPath = argv[2];
    fz_context *context = fz_new_context(NULL, NULL, FZ_STORE_UNLIMITED);
    fz_document *document = NULL;
    fz_pixmap *pixmap = NULL;
    int pageCount = 0;
    int status = EXIT_SUCCESS;

    if (context == NULL) {
        fprintf(stderr, "Unable to create a MuPDF context.\n");
        return EXIT_FAILURE;
    }

    fz_var(document);
    fz_var(pixmap);
    fz_var(pageCount);

    fz_try(context)
    {
        fz_register_document_handlers(context);
        document = fz_open_document(context, inputPath);
        pageCount = fz_count_pages(context, document);
        if (pageCount < 1) {
            fz_throw(context, FZ_ERROR_ARGUMENT, "The document has no pages.");
        }

        pixmap = fz_new_pixmap_from_page_number(
            context, document, 0, fz_identity, fz_device_rgb(context), 0);
        fz_save_pixmap_as_png(context, pixmap, outputPath);
    }
    fz_always(context)
    {
        fz_drop_pixmap(context, pixmap);
        fz_drop_document(context, document);
    }
    fz_catch(context)
    {
        fz_report_error(context);
        status = EXIT_FAILURE;
    }

    fz_drop_context(context);

    if (status == EXIT_SUCCESS) {
        printf("Rendered page 1 of %d to %s\n", pageCount, outputPath);
    }
    return status;
}
