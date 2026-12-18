#include "json.h"

#include <ctype.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct parser {
	const char *p, *end;
	int depth;
};

static void skip_ws(struct parser *ps) {
	while (ps->p < ps->end && isspace((unsigned char)*ps->p)) ps->p++;
}

static struct json *new_node(enum json_type t) {
	struct json *j = calloc(1, sizeof(*j));
	if (j) j->type = t;
	return j;
}

static void put_utf8(char **o, unsigned cp) {
	char *s = *o;
	if (cp < 0x80) *s++ = (char)cp;
	else if (cp < 0x800) { *s++ = (char)(0xC0 | cp >> 6); *s++ = (char)(0x80 | (cp & 0x3F)); }
	else if (cp < 0x10000) { *s++ = (char)(0xE0 | cp >> 12); *s++ = (char)(0x80 | ((cp >> 6) & 0x3F)); *s++ = (char)(0x80 | (cp & 0x3F)); }
	else { *s++ = (char)(0xF0 | cp >> 18); *s++ = (char)(0x80 | ((cp >> 12) & 0x3F)); *s++ = (char)(0x80 | ((cp >> 6) & 0x3F)); *s++ = (char)(0x80 | (cp & 0x3F)); }
	*o = s;
}

static char *parse_string_raw(struct parser *ps) {
	if (ps->p >= ps->end || *ps->p != '"') return NULL;
	ps->p++;
	const char *start = ps->p;
	size_t max = 0;
	while (ps->p < ps->end && *ps->p != '"') {
		if (*ps->p == '\\') ps->p++;
		ps->p++;
	}
	if (ps->p >= ps->end) return NULL;
	max = (size_t)(ps->p - start);
	char *out = malloc(max * 2 + 1), *o = out;
	if (!out) return NULL;
	for (const char *s = start; s < ps->p; s++) {
		if (*s != '\\') { *o++ = *s; continue; }
		s++;
		switch (*s) {
		case 'n': *o++ = '\n'; break;
		case 't': *o++ = '\t'; break;
		case 'r': *o++ = '\r'; break;
		case 'b': *o++ = '\b'; break;
		case 'f': *o++ = '\f'; break;
		case 'u': {
			unsigned cp = 0;
			for (int i = 1; i <= 4 && s + i < ps->p; i++) {
				char c = s[i];
				cp = cp * 16 + (unsigned)(isdigit((unsigned char)c) ? c - '0' : (tolower((unsigned char)c) - 'a' + 10));
			}
			s += 4;
			if (cp >= 0xD800 && cp < 0xDC00 && s + 6 < ps->p && s[1] == '\\' && s[2] == 'u') {
				unsigned lo = 0;
				for (int i = 3; i <= 6; i++) {
					char c = s[i];
					lo = lo * 16 + (unsigned)(isdigit((unsigned char)c) ? c - '0' : (tolower((unsigned char)c) - 'a' + 10));
				}
				cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
				s += 6;
			}
			put_utf8(&o, cp);
			break;
		}
		default: *o++ = *s;
		}
	}
	*o = 0;
	ps->p++; // closing quote
	return out;
}

static struct json *parse_value(struct parser *ps);

static struct json *parse_container(struct parser *ps, bool object) {
	struct json *j = new_node(object ? JSON_OBJECT : JSON_ARRAY), **tail = &j->child;
	ps->p++;
	skip_ws(ps);
	if (ps->p < ps->end && *ps->p == (object ? '}' : ']')) { ps->p++; return j; }
	while (ps->p < ps->end) {
		char *key = NULL;
		if (object) {
			skip_ws(ps);
			key = parse_string_raw(ps);
			skip_ws(ps);
			if (!key || ps->p >= ps->end || *ps->p != ':') { free(key); json_free(j); return NULL; }
			ps->p++;
		}
		struct json *v = parse_value(ps);
		if (!v) { free(key); json_free(j); return NULL; }
		v->key = key;
		*tail = v;
		tail = &v->next;
		skip_ws(ps);
		if (ps->p < ps->end && *ps->p == ',') { ps->p++; continue; }
		if (ps->p < ps->end && *ps->p == (object ? '}' : ']')) { ps->p++; return j; }
		break;
	}
	json_free(j);
	return NULL;
}

static struct json *parse_value(struct parser *ps) {
	skip_ws(ps);
	if (ps->p >= ps->end || ++ps->depth > 64) return NULL;
	struct json *j = NULL;
	char c = *ps->p;
	if (c == '{' || c == '[') {
		j = parse_container(ps, c == '{');
	} else if (c == '"') {
		char *s = parse_string_raw(ps);
		if (s) { j = new_node(JSON_STRING); j->string = s; }
	} else if (!strncmp(ps->p, "true", 4)) {
		j = new_node(JSON_BOOL); j->boolean = true; ps->p += 4;
	} else if (!strncmp(ps->p, "false", 5)) {
		j = new_node(JSON_BOOL); ps->p += 5;
	} else if (!strncmp(ps->p, "null", 4)) {
		j = new_node(JSON_NULL); ps->p += 4;
	} else {
		char *endp;
		double d = strtod(ps->p, &endp);
		if (endp != ps->p) { j = new_node(JSON_NUMBER); j->number = d; ps->p = endp; }
	}
	ps->depth--;
	return j;
}

struct json *json_parse(const char *text, size_t len) {
	// strtod needs a terminator: work on a copy.
	char *copy = malloc(len + 1);
	if (!copy) return NULL;
	memcpy(copy, text, len);
	copy[len] = 0;
	struct parser ps = {copy, copy + len, 0};
	struct json *j = parse_value(&ps);
	free(copy);
	return j;
}

void json_free(struct json *j) {
	while (j) {
		struct json *next = j->next;
		json_free(j->child);
		free(j->string);
		free(j->key);
		free(j);
		j = next;
	}
}

const struct json *json_get(const struct json *obj, const char *key) {
	if (!obj || obj->type != JSON_OBJECT) return NULL;
	for (const struct json *c = obj->child; c; c = c->next)
		if (c->key && !strcmp(c->key, key)) return c;
	return NULL;
}

double json_num(const struct json *j, double fallback) {
	return j && j->type == JSON_NUMBER ? j->number : fallback;
}

const char *json_str(const struct json *j) {
	return j && j->type == JSON_STRING ? j->string : NULL;
}

bool json_is_null(const struct json *j) {
	return !j || j->type == JSON_NULL;
}

static void jbuf_reserve(struct jbuf *b, size_t extra) {
	if (b->len + extra + 1 <= b->cap) return;
	size_t cap = b->cap ? b->cap : 256;
	while (cap < b->len + extra + 1) cap *= 2;
	b->data = realloc(b->data, cap);
	b->cap = cap;
}

void jbuf_append(struct jbuf *b, const char *s) {
	size_t n = strlen(s);
	jbuf_reserve(b, n);
	memcpy(b->data + b->len, s, n + 1);
	b->len += n;
}

void jbuf_printf(struct jbuf *b, const char *fmt, ...) {
	va_list ap;
	va_start(ap, fmt);
	int n = vsnprintf(NULL, 0, fmt, ap);
	va_end(ap);
	if (n < 0) return;
	jbuf_reserve(b, (size_t)n);
	va_start(ap, fmt);
	vsnprintf(b->data + b->len, (size_t)n + 1, fmt, ap);
	va_end(ap);
	b->len += (size_t)n;
}

void jbuf_string(struct jbuf *b, const char *s) {
	jbuf_append(b, "\"");
	for (; s && *s; s++) {
		unsigned char c = (unsigned char)*s;
		if (c == '"' || c == '\\') jbuf_printf(b, "\\%c", c);
		else if (c < 0x20) jbuf_printf(b, "\\u%04x", c);
		else { char t[2] = {(char)c, 0}; jbuf_append(b, t); }
	}
	jbuf_append(b, "\"");
}
