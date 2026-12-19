#include "json.h"

#include <charconv>
#include <cmath>
#include <cstdio>
#include <limits>

namespace klara {

namespace {

void put_utf8(std::string &o, uint32_t cp) {
	if (cp < 0x80) {
		o += char(cp);
	} else if (cp < 0x800) {
		o += char(0xC0 | cp >> 6);
		o += char(0x80 | (cp & 0x3F));
	} else if (cp < 0x10000) {
		o += char(0xE0 | cp >> 12);
		o += char(0x80 | ((cp >> 6) & 0x3F));
		o += char(0x80 | (cp & 0x3F));
	} else {
		o += char(0xF0 | cp >> 18);
		o += char(0x80 | ((cp >> 12) & 0x3F));
		o += char(0x80 | ((cp >> 6) & 0x3F));
		o += char(0x80 | (cp & 0x3F));
	}
}

} // namespace

class JsonParser {
 public:
	explicit JsonParser(std::string_view text) : p_(text.data()), end_(text.data() + text.size()) {}

	bool value(Json &out) {
		space();
		if (p_ == end_ || depth_ == 64) return false;
		depth_++;
		const bool ok = any(out);
		depth_--;
		return ok;
	}

 private:
	void space() {
		while (p_ != end_ && (*p_ == ' ' || *p_ == '\t' || *p_ == '\n' || *p_ == '\r')) p_++;
	}

	bool take(char c) {
		space();
		if (p_ == end_ || *p_ != c) return false;
		p_++;
		return true;
	}

	bool word(std::string_view w) {
		if (!std::string_view(p_, size_t(end_ - p_)).starts_with(w)) return false;
		p_ += w.size();
		return true;
	}

	bool any(Json &out) {
		switch (*p_) {
		case '{': return object(out.value_.emplace<Json::Object>());
		case '[': return array(out.value_.emplace<Json::Array>());
		case '"': return string(out.value_.emplace<std::string>());
		case 't': out.value_ = true; return word("true");
		case 'f': out.value_ = false; return word("false");
		case 'n': return word("null");
		default: break;
		}
		if (*p_ != '-' && (*p_ < '0' || *p_ > '9')) return false;
		const auto [rest, error] = std::from_chars(p_, end_, out.value_.emplace<double>());
		if (rest == p_ || error == std::errc::invalid_argument) return false;
		p_ = rest;
		return true;
	}

	bool object(Json::Object &out) {
		p_++;
		if (take('}')) return true;
		do {
			space();
			auto &[key, member] = out.emplace_back();
			if (!string(key) || !take(':') || !value(member)) return false;
		} while (take(','));
		return take('}');
	}

	bool array(Json::Array &out) {
		p_++;
		if (take(']')) return true;
		do {
			if (!value(out.emplace_back())) return false;
		} while (take(','));
		return take(']');
	}

	std::optional<uint32_t> hex4() {
		uint32_t v = 0;
		if (end_ - p_ < 4) return std::nullopt;
		const auto [rest, error] = std::from_chars(p_, p_ + 4, v, 16);
		if (rest != p_ + 4 || error != std::errc()) return std::nullopt;
		p_ = rest;
		return v;
	}

	bool string(std::string &out) {
		if (p_ == end_ || *p_ != '"') return false;
		p_++;
		for (;;) {
			const char *from = p_;
			while (p_ != end_ && *p_ != '"' && *p_ != '\\') p_++;
			out.append(from, p_);
			if (p_ == end_) return false;
			if (*p_++ == '"') return true;
			if (p_ == end_) return false;
			switch (const char c = *p_++) {
			case 'n': out += '\n'; break;
			case 't': out += '\t'; break;
			case 'r': out += '\r'; break;
			case 'b': out += '\b'; break;
			case 'f': out += '\f'; break;
			case 'u': {
				auto cp = hex4();
				if (!cp) return false;
				if (*cp >= 0xD800 && *cp < 0xDC00 && word("\\u")) {
					const auto low = hex4();
					if (!low) return false;
					*cp = *low >= 0xDC00 && *low < 0xE000 ? 0x10000 + ((*cp - 0xD800) << 10) + (*low - 0xDC00) : 0xFFFD;
				}
				put_utf8(out, *cp >= 0xD800 && *cp < 0xE000 ? 0xFFFD : *cp); // half a pair is no character
				break;
			}
			default: out += c;
			}
		}
	}

	const char *p_, *const end_;
	int depth_ = 0;
};

std::optional<Json> Json::parse(std::string_view text) {
	Json out;
	if (!JsonParser(text).value(out)) return std::nullopt;
	return out;
}

std::optional<bool> Json::boolean() const {
	const bool *b = std::get_if<bool>(&value_);
	return b ? std::optional(*b) : std::nullopt;
}

double Json::number(double fallback) const {
	const double *d = std::get_if<double>(&value_);
	return d ? *d : fallback;
}

int Json::integer(int fallback) const {
	const double d = number(fallback);
	if (std::isnan(d)) return fallback;
	using limits = std::numeric_limits<int>;
	return d <= limits::min() ? limits::min() : d >= limits::max() ? limits::max() : int(d);
}

uint32_t Json::id() const {
	const double d = number();
	return d >= 1 && d <= std::numeric_limits<uint32_t>::max() ? uint32_t(d) : 0;
}

const std::string *Json::string() const {
	return std::get_if<std::string>(&value_);
}

std::string Json::text(std::string_view fallback) const {
	const std::string *s = string();
	return s ? *s : std::string(fallback);
}

const Json::Array &Json::items() const {
	static const Array none;
	const Array *a = std::get_if<Array>(&value_);
	return a ? *a : none;
}

const Json &Json::operator[](std::string_view key) const {
	static const Json none;
	if (const Object *o = std::get_if<Object>(&value_)) {
		for (const auto &[k, v] : *o) {
			if (k == key) return v;
		}
	}
	return none;
}

void json_quote(std::string &out, std::string_view text) {
	out.reserve(out.size() + text.size() + 2);
	out += '"';
	for (size_t from = 0, i = 0;; i++) {
		const bool end = i == text.size();
		const unsigned char c = end ? 0 : static_cast<unsigned char>(text[i]);
		if (!end && c >= 0x20 && c != '"' && c != '\\') continue;
		out.append(text, from, i - from);
		from = i + 1;
		if (end) break;
		if (c >= 0x20) {
			out += '\\';
			out += char(c);
		} else {
			char code[7];
			snprintf(code, sizeof(code), "\\u%04x", c);
			out += code;
		}
	}
	out += '"';
}

JsonObject &JsonObject::raw(std::string_view key, std::string_view json) {
	if (out_.size() > 1) out_ += ',';
	json_quote(out_, key);
	out_ += ':';
	out_ += json;
	return *this;
}

JsonObject &JsonObject::add(std::string_view key, std::string_view v) {
	std::string quoted;
	json_quote(quoted, v);
	return raw(key, quoted);
}

JsonObject &JsonObject::add(std::string_view key, double v) {
	char digits[32];
	const auto end = std::to_chars(digits, digits + sizeof(digits), v).ptr;
	return raw(key, std::isfinite(v) ? std::string_view(digits, size_t(end - digits)) : "null");
}

} // namespace klara
