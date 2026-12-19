// The parts of wlroots the bridge needs. Its other headers are C only.
#pragma once

extern "C" {
#include <wayland-server-core.h>
#include <wlr/interfaces/wlr_buffer.h>
#include <wlr/render/dmabuf.h>
#include <wlr/types/wlr_buffer.h>
#include <wlr/util/log.h>
}
