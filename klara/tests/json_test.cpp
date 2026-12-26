#undef NDEBUG
#include "json.hpp"

#include <cassert>
#include <cstdio>

using klara::Json;

int main() {
	auto j = Json::parse(R"({"method":"layout","args":{"windows":[{"id":3,"x":10.5,"y":-2},{"id":4}],)"
		R"("ok":true,"none":null,"s":"a\"b\u00e9\n\ud83d\ude00"}})");
	assert(j);
	assert((*j)["method"].str() == "layout");
	auto &args = (*j)["args"];
	auto &w = args["windows"].items();
	assert(w.size() == 2 && w[0]["id"].integer() == 3 && w[0]["x"].num() == 10.5 && w[0]["y"].num() == -2);
	assert(w[1]["id"].integer() == 4 && w[1]["x"].num(7) == 7);
	assert(args["ok"].boolean());
	assert(args["none"].is_null() && args["missing"]["deeper"].is_null());
	assert(args["s"].str() == "a\"b\xc3\xa9\n\xf0\x9f\x98\x80");

	for (auto bad : {"{\"a\":", "[1,2", "", "[1] x", "\"\\ud800\"", "{\"a\" 1}", "tru"}) assert(!Json::parse(bad));
	assert(!Json::parse(std::string(5000, '[')));

	auto out = Json::object({{"t", "q\"\\\n"}, {"n", 7}, {"b", false}, {"z", nullptr}, {"a", Json::Array{1, 2.5}}});
	assert(out.dump() == R"({"t":"q\"\\\u000a","n":7,"b":false,"z":null,"a":[1,2.5]})");
	std::puts("json ok");
}
