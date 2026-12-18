#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "json.h"

int main(void) {
	const char *t = "{\"method\":\"layout\",\"args\":{\"windows\":[{\"id\":3,\"x\":10.5,\"y\":-2},{\"id\":4}],"
		"\"ok\":true,\"none\":null,\"s\":\"a\\\"b\\u00e9\\n\"}}";
	struct json *j = json_parse(t, strlen(t));
	assert(j);
	assert(!strcmp(json_str(json_get(j, "method")), "layout"));
	const struct json *args = json_get(j, "args");
	const struct json *w = json_get(args, "windows")->child;
	assert(json_num(json_get(w, "id"), 0) == 3);
	assert(json_num(json_get(w, "x"), 0) == 10.5);
	assert(json_num(json_get(w->next, "id"), 0) == 4);
	assert(json_get(args, "ok")->boolean);
	assert(json_is_null(json_get(args, "none")));
	assert(!strcmp(json_str(json_get(args, "s")), "a\"b\xc3\xa9\n"));
	json_free(j);
	assert(!json_parse("{\"a\":", 5));
	assert(!json_parse("[1,2", 4));

	struct jbuf b = {0};
	jbuf_append(&b, "{\"t\":");
	jbuf_string(&b, "q\"\\\n");
	jbuf_printf(&b, ",\"n\":%d}", 7);
	assert(!strcmp(b.data, "{\"t\":\"q\\\"\\\\\\u000a\",\"n\":7}"));
	free(b.data);
	puts("json ok");
	return 0;
}
