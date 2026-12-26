#include "json.hpp"

#include <charconv>
#include <cmath>
#include <format>
#include <optional>

namespace klara {
namespace {

class Parser {
public:
	explicit Parser(std::string_view t) : text_(t) {}

	std::expected<Json, std::string> run() {
		auto v = value();
		ws();
		if (!v || pos_ != text_.size()) return std::unexpected(std::format("bad JSON at offset {}", pos_));
		return std::move(*v);
	}

private:
	void ws() {
		while (pos_ < text_.size() && std::string_view(" \t\r\n").contains(text_[pos_])) pos_++;
	}
	bool eat(char c) {
		ws();
		if (pos_ >= text_.size() || text_[pos_] != c) return false;
		pos_++;
		return true;
	}
	bool eat(std::string_view word) {
		if (!text_.substr(pos_).starts_with(word)) return false;
		pos_ += word.size();
		return true;
	}

	std::optional<unsigned> hex4() {
		unsigned v = 0;
		if (pos_ + 4 > text_.size()) return {};
		auto *b = text_.data() + pos_;
		if (std::from_chars(b, b + 4, v, 16).ptr != b + 4) return {};
		pos_ += 4;
		return v;
	}

	static void utf8(std::string &o, unsigned c) {
		auto put = [&](unsigned b) { o += static_cast<char>(b); };
		if (c < 0x80) put(c);
		else if (c < 0x800) put(0xC0 | c >> 6), put(0x80 | (c & 0x3F));
		else if (c < 0x10000) put(0xE0 | c >> 12), put(0x80 | (c >> 6 & 0x3F)), put(0x80 | (c & 0x3F));
		else put(0xF0 | c >> 18), put(0x80 | (c >> 12 & 0x3F)), put(0x80 | (c >> 6 & 0x3F)), put(0x80 | (c & 0x3F));
	}

	std::optional<std::string> string() {
		if (!eat('"')) return {};
		std::string out;
		while (pos_ < text_.size()) {
			char c = text_[pos_++];
			if (c == '"') return out;
			if (c != '\\') {
				out += c;
				continue;
			}
			if (pos_ >= text_.size()) return {};
			switch (c = text_[pos_++]) {
			case 'n': out += '\n'; break;
			case 't': out += '\t'; break;
			case 'r': out += '\r'; break;
			case 'b': out += '\b'; break;
			case 'f': out += '\f'; break;
			case 'u': {
				auto cp = hex4();
				if (!cp) return {};
				if (*cp >= 0xD800 && *cp < 0xDC00) { // surrogate pair
					auto lo = eat("\\u") ? hex4() : std::nullopt;
					if (!lo || *lo < 0xDC00 || *lo > 0xDFFF) return {};
					cp = 0x10000 + ((*cp - 0xD800) << 10) + (*lo - 0xDC00);
				}
				utf8(out, *cp);
				break;
			}
			default: out += c;
			}
		}
		return {};
	}

	std::optional<Json> value() {
		ws();
		if (pos_ >= text_.size() || depth_ >= 64) return {};
		struct Depth {
			int &d;
			explicit Depth(int &d) : d(d) { d++; }
			~Depth() { d--; }
		} guard(depth_);
		switch (text_[pos_]) {
		case '{': return object();
		case '[': return array();
		case '"': return string().transform([](std::string s) { return Json(std::move(s)); });
		case 't': return eat("true") ? std::optional(Json(true)) : std::nullopt;
		case 'f': return eat("false") ? std::optional(Json(false)) : std::nullopt;
		case 'n': return eat("null") ? std::optional(Json()) : std::nullopt;
		default: {
			double d;
			auto [end, ec] = std::from_chars(text_.data() + pos_, text_.data() + text_.size(), d);
			if (ec != std::errc()) return {};
			pos_ = static_cast<size_t>(end - text_.data());
			return Json(d);
		}
		}
	}

	std::optional<Json> array() {
		Json::Array out;
		pos_++;
		if (eat(']')) return Json(std::move(out));
		do {
			auto v = value();
			if (!v) return {};
			out.push_back(std::move(*v));
		} while (eat(','));
		if (!eat(']')) return {};
		return Json(std::move(out));
	}

	std::optional<Json> object();

	std::string_view text_;
	size_t pos_ = 0;
	int depth_ = 0;
};

std::optional<Json> Parser::object() {
	Json::Object out;
	pos_++;
	if (!eat('}')) {
		do {
			auto key = string();
			if (!key || !eat(':')) return {};
			auto v = value();
			if (!v) return {};
			out.emplace_back(std::move(*key), std::move(*v));
		} while (eat(','));
		if (!eat('}')) return {};
	}
	return Json::from_members(std::move(out));
}

const Json null_json;
const Json::Array no_items;

void quote(std::string &out, std::string_view s) {
	out += '"';
	for (char c : s) {
		if (c == '"' || c == '\\') out += '\\', out += c;
		else if (static_cast<unsigned char>(c) < 0x20) out += std::format("\\u{:04x}", static_cast<unsigned>(c));
		else out += c;
	}
	out += '"';
}

} // namespace

std::expected<Json, std::string> Json::parse(std::string_view text) { return Parser(text).run(); }

const Json &Json::operator[](std::string_view key) const {
	if (auto *o = std::get_if<Object>(&v_))
		for (auto &[k, v] : *o)
			if (k == key) return v;
	return null_json;
}

double Json::num(double fallback) const {
	auto *d = std::get_if<double>(&v_);
	return d ? *d : fallback;
}

bool Json::boolean(bool fallback) const {
	auto *b = std::get_if<bool>(&v_);
	return b ? *b : fallback;
}

std::string_view Json::str() const {
	auto *s = std::get_if<std::string>(&v_);
	return s ? std::string_view(*s) : std::string_view();
}

const Json::Array &Json::items() const {
	auto *a = std::get_if<Array>(&v_);
	return a ? *a : no_items;
}

std::string Json::dump() const {
	std::string out;
	write(out);
	return out;
}

void Json::write(std::string &out) const {
	if (is_null()) out += "null";
	else if (auto *b = std::get_if<bool>(&v_)) out += *b ? "true" : "false";
	else if (auto *d = std::get_if<double>(&v_)) out += std::isfinite(*d) ? std::format("{}", *d) : "null";
	else if (auto *s = std::get_if<std::string>(&v_)) quote(out, *s);
	else if (auto *a = std::get_if<Array>(&v_)) {
		out += '[';
		for (bool first = true; auto &v : *a) {
			if (!std::exchange(first, false)) out += ',';
			v.write(out);
		}
		out += ']';
	} else if (auto *o = std::get_if<Object>(&v_)) {
		out += '{';
		for (bool first = true; auto &[k, v] : *o) {
			if (!std::exchange(first, false)) out += ',';
			quote(out, k);
			out += ':';
			v.write(out);
		}
		out += '}';
	}
}

} // namespace klara
