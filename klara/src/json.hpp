// Minimal JSON for the Flutter JSON codecs (klara/shell, flutter/keyevent…).
#pragma once

#include <concepts>
#include <cstddef>
#include <expected>
#include <initializer_list>
#include <string>
#include <string_view>
#include <utility>
#include <variant>
#include <vector>

namespace klara {

class Json {
public:
	using Array = std::vector<Json>;
	using Member = std::pair<std::string, Json>;
	using Object = std::vector<Member>; // keeps order; objects here are tiny

	Json() = default;
	Json(std::nullptr_t) {}
	Json(std::same_as<bool> auto b) : v_(b) {}
	template <class N>
		requires(std::integral<N> || std::floating_point<N>) && (!std::same_as<N, bool>)
	Json(N n) : v_(static_cast<double>(n)) {}
	Json(std::string s) : v_(std::move(s)) {}
	Json(std::string_view s) : v_(std::string(s)) {}
	Json(const char *s) : v_(std::string(s ? s : "")) {}
	Json(Array a) : v_(std::move(a)) {}
	static Json object(std::initializer_list<Member> members) { return from_members(Object(members)); }
	static Json from_members(Object members) {
		Json j;
		j.v_ = std::move(members);
		return j;
	}

	static std::expected<Json, std::string> parse(std::string_view text);
	std::string dump() const;

	// Lookups never fail: a missing member is null, a wrong type gives the
	// fallback.
	const Json &operator[](std::string_view key) const;
	bool is_null() const { return std::holds_alternative<std::monostate>(v_); }
	double num(double fallback = 0) const;
	int integer(int fallback = 0) const { return static_cast<int>(num(fallback)); }
	bool boolean(bool fallback = false) const;
	const bool *if_bool() const { return std::get_if<bool>(&v_); }
	std::string_view str() const;
	const Array &items() const;

private:
	void write(std::string &out) const;
	std::variant<std::monostate, bool, double, std::string, Array, Object> v_;
};

} // namespace klara
