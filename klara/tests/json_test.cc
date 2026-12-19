#include <cstdio>
#include <cstdlib>

#include "json.h"

using klara::Json;
using klara::JsonObject;

#define CHECK(x) \
	do { \
		if (!(x)) { \
			fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #x); \
			exit(1); \
		} \
	} while (0)

static Json parsed(const char *text) {
	const auto j = Json::parse(text);
	CHECK(j);
	return *j;
}

int main() {
	const Json j = parsed(R"({"method":"layout","args":{"windows":[{"id":3,"x":10.5,"y":-2},{"id":4}],)"
		R"("ok":true,"none":null,"s":"a\"b\u00e9\n"}})");
	CHECK(j["method"].text() == "layout");
	const Json &args = j["args"];
	const auto &w = args["windows"].items();
	CHECK(w.size() == 2 && w[0]["id"].id() == 3 && w[1]["id"].id() == 4);
	CHECK(w[0]["x"].number() == 10.5 && w[0]["x"].integer() == 10 && w[0]["y"].integer() == -2);
	CHECK(args["ok"].boolean() == true && !args["none"].boolean());
	CHECK(args["none"].is_null() && args["missing"]["deeper"].is_null());
	CHECK(args["s"].text() == "a\"b\xc3\xa9\n");
	CHECK(args["s"].integer(7) == 7 && args["s"].items().empty() && args["ok"].text("x") == "x");
	CHECK(parsed(" [ ] ").items().empty() && parsed("{ }")["a"].is_null());
	CHECK(parsed("-1.5e3").number() == -1500 && parsed("1e300").integer() == 2147483647 && parsed("-1").id() == 0);
	CHECK(parsed(R"("\ud83d\ude00")").text() == "\xf0\x9f\x98\x80");
	CHECK(parsed(R"("\ud83dx\ude00")").text() == "\xef\xbf\xbdx\xef\xbf\xbd"); // halves of pairs
	for (const char *bad : {"", "{\"a\":", "[1,2", "[1,]", "{\"a\" 1}", "\"a", "\"\\", "\"\\u12", "\"\\u12g4\"", "nul", "nan", "-"}) {
		CHECK(!Json::parse(bad));
	}
	CHECK(!Json::parse(std::string(100000, '[')));

	CHECK(JsonObject().text() == "{}");
	CHECK(JsonObject().add("t", "q\"\\\n").add("n", 7).add("b", true).add("d", 1.25).add("null", static_cast<const char *>(nullptr)).raw("o", "[1]").text()
		== "{\"t\":\"q\\\"\\\\\\u000a\",\"n\":7,\"b\":true,\"d\":1.25,\"null\":\"\",\"o\":[1]}");
	puts("json ok");
}
