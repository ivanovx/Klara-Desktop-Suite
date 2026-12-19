// JSON for the Flutter JSON codecs (klara/shell, flutter/keyevent,
// flutter/platform …).
#pragma once

#include <concepts>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <variant>
#include <vector>

namespace klara {

// A parsed value. Reading something that is not there, or is something else,
// gives null or the fallback, so calls need no checks in between.
class Json {
 public:
	using Array = std::vector<Json>;
	using Object = std::vector<std::pair<std::string, Json>>;

	Json() = default;
	static std::optional<Json> parse(std::string_view text);

	bool is_null() const { return std::holds_alternative<std::monostate>(value_); }
	std::optional<bool> boolean() const;
	double number(double fallback = 0) const;
	int integer(int fallback = 0) const; // what does not fit becomes the nearest
	uint32_t id() const;                 // 0 if it is none
	const std::string *string() const;   // null if it is none
	std::string text(std::string_view fallback = {}) const;
	const Array &items() const;                      // empty if not an array
	const Json &operator[](std::string_view key) const; // a member of an object

 private:
	friend class JsonParser;
	std::variant<std::monostate, bool, double, std::string, Array, Object> value_;
};

// Appends `text` in quotes, escaped.
void json_quote(std::string &out, std::string_view text);

// Writes an object: JsonObject().add("id", 3).add("title", "…").text()
class JsonObject {
 public:
	JsonObject &add(std::string_view key, std::same_as<bool> auto v) { return raw(key, v ? "true" : "false"); }
	template <std::integral T>
		requires(!std::same_as<T, bool>)
	JsonObject &add(std::string_view key, T v) {
		return raw(key, std::to_string(v));
	}
	JsonObject &add(std::string_view key, double v);
	JsonObject &add(std::string_view key, std::string_view v);
	JsonObject &add(std::string_view key, const char *v) { return add(key, std::string_view(v ? v : "")); }
	JsonObject &raw(std::string_view key, std::string_view json); // is JSON already
	std::string text() const { return out_ + "}"; }

 private:
	std::string out_ = "{";
};

} // namespace klara
