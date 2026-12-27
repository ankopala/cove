COVE_PATCH_DIR := $(dir $(lastword $(MAKEFILE_LIST)))
# Override only the patched objects, using the upstream compiler and flags.
COVE_HTML_OBJECTS := epub-doc.o html-parse.o html-layout.o html-outline.o html-font.o css-apply.o css-parse.o
$(addprefix $(OUT)/source/html/,$(COVE_HTML_OBJECTS)): $(OUT)/source/html/%.o: $(OUT)/../../%.c $(OUT)/../../html-imp.h
	$(CC_CMD) $(WARNING_CFLAGS) -Wdeclaration-after-statement $(LIB_CFLAGS) $(THIRD_CFLAGS) -Isource/html -I$(COVE_PATCH_DIR)

$(OUT)/source/cbz/mucbz.o $(OUT)/source/cbz/muimg.o: $(OUT)/source/cbz/%.o: $(OUT)/../../%.c
	$(CC_CMD) $(WARNING_CFLAGS) $(LIB_CFLAGS) $(THIRD_CFLAGS) -Isource/cbz

$(OUT)/source/fitz/image.o: $(OUT)/../../image.c $(COVE_PATCH_DIR)webp.inc
	$(CC_CMD) $(WARNING_CFLAGS) $(LIB_CFLAGS) $(THIRD_CFLAGS) -Isource/fitz -I$(COVE_PATCH_DIR)

$(OUT)/source/html/html-parse.o: $(COVE_PATCH_DIR)image-path.inc
$(OUT)/source/svg/svg-run.o: $(OUT)/../../svg-run.c $(COVE_PATCH_DIR)image-path.inc
	$(CC_CMD) $(WARNING_CFLAGS) $(LIB_CFLAGS) $(THIRD_CFLAGS) -Isource/svg -I$(COVE_PATCH_DIR)
$(OUT)/source/html/html-parse.o: $(COVE_PATCH_DIR)background-parse.inc $(COVE_PATCH_DIR)mathml.inc $(COVE_PATCH_DIR)fixed-viewport.inc $(COVE_PATCH_DIR)static-media.inc
$(OUT)/source/html/html-layout.o: $(COVE_PATCH_DIR)background-draw.inc
$(OUT)/source/html/epub-doc.o: $(COVE_PATCH_DIR)epub-media.inc

# Unmodified readers also access private HTML fields (e.g. FB2 page count).
# Pre-include the same header as the patched objects before quoted includes
# in the upstream source directory can select the original definitions.
COVE_HTML_READERS := html-doc.o xml-dom.o mobi.o md.o office.o
$(addprefix $(OUT)/source/html/,$(COVE_HTML_READERS)): $(OUT)/source/html/%.o: source/html/%.c $(OUT)/../../html-imp.h
	$(CC_CMD) $(WARNING_CFLAGS) $(LIB_CFLAGS) $(THIRD_CFLAGS) -Isource/html -include $(OUT)/../../html-imp.h

$(OUT)/source/fitz/stext-search.o: $(OUT)/../../stext-search.c
	$(CC_CMD) $(WARNING_CFLAGS) $(LIB_CFLAGS) $(THIRD_CFLAGS) -Isource/fitz
