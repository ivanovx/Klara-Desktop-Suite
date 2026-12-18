// Minimal JSON for the Flutter JSON codecs (klara/shell, flutter/keyevent,
// flutter/platform …). Parses into a small tree; writes with jbuf_*.
#pragma once

#include <stdbool.h>
#include <stddef.h>

enum json_type { JSON_NULL, JSON_BOOL, JSON_NUMBER, JSON_STRING, JSON_ARRAY, JSON_OBJECT };

struct json {
	enum json_type type;
	bool boolean;
	double number;
	char *string;         // JSON_STRING value
	char *key;            // member name when inside an object
	struct json *child;   // first element / member
	struct json *next;    // next sibling
};

struct json *json_parse(const char *text, size_t len);
void json_free(struct json *j);
const struct json *json_get(const struct json *obj, const char *key);
double json_num(const struct json *j, double fallback);
const char *json_str(const struct json *j); // NULL if not a string
bool json_is_null(const struct json *j);

// Growable output buffer.
struct jbuf {
	char *data;
	size_t len, cap;
};
void jbuf_append(struct jbuf *b, const char *s);
void jbuf_printf(struct jbuf *b, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
void jbuf_string(struct jbuf *b, const char *s); // quoted + escaped
