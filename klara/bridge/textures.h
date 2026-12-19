// The contents of client windows as textures for Flutter.
#pragma once

#include <array>
#include <atomic>
#include <functional>
#include <memory>
#include <mutex>
#include <unordered_map>

#include "flutter_embedder.h"
#include "gpu.h"
#include "threads.h"

namespace klara {

class Textures {
 public:
	struct Events { // on the main thread
		std::function<void(uint32_t id, uint32_t serial, int width, int height)> ready;
		std::function<void(uint32_t id)> shown;
	};

	Textures(Gpu &gpu, LoopQueue &main, Events events);
	~Textures(); // the engine is gone

	// Main thread.
	void update(uint32_t id, wlr_buffer *buffer, uint32_t serial);
	void forget(uint32_t id);

	// Raster thread.
	bool frame(int64_t id, FlutterOpenGLTexture *out);

 private:
	// One picture of a client. While Flutter paints one, the next is uploaded
	// into another.
	struct Image {
		GLuint name = 0;
		int width = 0, height = 0;
		EGLImageKHR shared = EGL_NO_IMAGE_KHR;
		wlr_buffer *holds = nullptr; // the client picture behind `shared`
		GLsync ready = nullptr;
		int readers = 0;             // Flutter has it
	};
	struct Client {
		uint32_t id = 0;
		std::mutex mutex;
		std::array<Image, 4> images;
		int front = -1;
		bool fresh = false; // `front` has not been painted yet
		bool gone = false;
	};
	struct Reading {
		Textures *textures;
		std::shared_ptr<Client> client;
		int image;
	};

	// A client picture on its way: either pixels or a dmabuf.
	struct Source {
		wlr_buffer *buffer;
		uint32_t serial;
		const void *pixels = nullptr;
		size_t stride = 0;
		wlr_dmabuf_attributes dmabuf = {};
	};

	TaskThread &uploader(uint32_t id) { return *uploaders_[id % uploaders_.size()]; }
	void upload(const std::shared_ptr<Client> &client, const Source &source);
	void wipe_unread(Client &client);
	void wipe(Image &image);
	void release(wlr_buffer *buffer);
	std::shared_ptr<Client> find(uint32_t id);

	Gpu &gpu_;
	LoopQueue &main_;
	const Events events_;
	std::mutex mutex_;
	std::unordered_map<uint32_t, std::shared_ptr<Client>> clients_;
	// A client always has the same thread, so its pictures stay in order.
	std::array<std::unique_ptr<TaskThread>, 2> uploaders_;
	std::atomic<int64_t> upload_us_{0};
	std::atomic<int> uploads_{0};
	int64_t log_at_ = 0;
};

} // namespace klara
