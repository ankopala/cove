# Override only the patched objects, using the upstream compiler and flags.
COVE_HTML_OBJECTS := epub-doc.o html-parse.o html-layout.o html-outline.o html-font.o css-apply.o css-parse.o
$(addprefix $(OUT)/source/html/,$(COVE_HTML_OBJECTS)): $(OUT)/source/html/%.o: $(OUT)/../../%.c $(OUT)/../../html-imp.h
	$(CC_CMD) $(WARNING_CFLAGS) -Wdeclaration-after-statement $(LIB_CFLAGS) $(THIRD_CFLAGS) -Isource/html

$(OUT)/source/cbz/mucbz.o $(OUT)/source/cbz/muimg.o: $(OUT)/source/cbz/%.o: $(OUT)/../../%.c
	$(CC_CMD) $(WARNING_CFLAGS) $(LIB_CFLAGS) $(THIRD_CFLAGS) -Isource/cbz

COVE_PATCH_DIR := $(dir $(lastword $(MAKEFILE_LIST)))
$(OUT)/source/fitz/image.o: $(OUT)/../../image.c $(COVE_PATCH_DIR)webp.inc
	$(CC_CMD) $(WARNING_CFLAGS) $(LIB_CFLAGS) $(THIRD_CFLAGS) -Isource/fitz -I$(COVE_PATCH_DIR)
