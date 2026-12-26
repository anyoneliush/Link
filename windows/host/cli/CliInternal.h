#pragma once
#include "Json.h"
#include <optional>
#include <string>

namespace tv::cli {
int fail(const std::string& msg);
std::optional<JsonDoc> fetchStatus();
int emitStatus(const JsonDoc& statusDoc);
int runStatus();
int runStart();
int runStop();
} // namespace tv::cli
