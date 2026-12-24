# Override only the patched objects, using the upstream compiler and flags.
COVE_HTML_OBJECTS := epub-doc.o html-parse.o html-layout.o html-outline.o html-font.o css-apply.o css-parse.o
$(addprefix $(OUT)/source/html/,$(COVE_HTML_OBJECTS)): $(OUT)/source/html/%.o: $(OUT)/../../%.c $(OUT)/../../html-imp.h
	$(CC_CMD) $(WARNING_CFLAGS) -Wdeclaration-after-statement $(LIB_CFLAGS) $(THIRD_CFLAGS) -Isource/html
