#include "textures.h"

#include <drm_fourcc.h>

#include "frames.h" // now_us

namespace klara {

Textures::Textures(Gpu &gpu, LoopQueue &main, Events events) : gpu_(gpu), main_(main), events_(std::move(events)) {
	for (auto &u : uploaders_) {
		const EGLContext context = gpu_.new_context();
		u = std::make_unique<TaskThread>(
			"klara-upload", [this, context] { gpu_.make_current(context); }, [this] { gpu_.clear_current(); });
	}
}

Textures::~Textures() {
	for (auto &[id, c] : clients_) {
		uploader(id).post([this, c = c] {
			std::lock_guard lock(c->mutex);
			for (Image &i : c->images) wipe(i);
		});
	}
	for (auto &u : uploaders_) u.reset();
	main_.drain();
}

std::shared_ptr<Textures::Client> Textures::find(uint32_t id) {
	std::lock_guard lock(mutex_);
	auto it = clients_.find(id);
	return it == clients_.end() ? nullptr : it->second;
}

void Textures::update(uint32_t id, wlr_buffer *buffer, uint32_t serial) {
	Source source = {.buffer = buffer, .serial = serial};
	if (!gpu_.shares_buffers() || !wlr_buffer_get_dmabuf(buffer, &source.dmabuf)) {
		// wlroots wants accesses to a buffer one at a time, and others may
		// begin while this one is uploaded. The memory stays where it is as
		// long as the buffer is locked, and nobody writes to it.
		void *data;
		uint32_t format;
		if (!wlr_buffer_begin_data_ptr_access(buffer, WLR_BUFFER_DATA_PTR_ACCESS_READ, &data, &format, &source.stride)) return;
		wlr_buffer_end_data_ptr_access(buffer);
		if (format != DRM_FORMAT_ARGB8888) return;
		source.pixels = data;
	}
	std::shared_ptr<Client> client;
	{
		std::lock_guard lock(mutex_);
		auto &c = clients_[id];
		if (!c) {
			c = std::make_shared<Client>();
			c->id = id;
		}
		client = c;
	}
	wlr_buffer_lock(buffer);
	uploader(id).post([this, client, source] { upload(client, source); });
}

void Textures::forget(uint32_t id) {
	std::shared_ptr<Client> client;
	{
		std::lock_guard lock(mutex_);
		auto it = clients_.find(id);
		if (it == clients_.end()) return;
		client = std::move(it->second);
		clients_.erase(it);
	}
	uploader(id).post([this, client] {
		std::lock_guard lock(client->mutex);
		client->gone = true;
		wipe_unread(*client);
	});
}

// What Flutter still has goes when it gives it back.
void Textures::wipe_unread(Client &client) {
	for (Image &i : client.images) {
		if (i.readers == 0) wipe(i);
	}
}

void Textures::release(wlr_buffer *buffer) {
	main_.post([buffer] { wlr_buffer_unlock(buffer); });
}

// Upload thread, the client's mutex held.
void Textures::wipe(Image &i) {
	if (i.ready) glDeleteSync(i.ready);
	if (i.name) glDeleteTextures(1, &i.name);
	if (i.shared != EGL_NO_IMAGE_KHR) gpu_.free_image(i.shared);
	if (i.holds) release(i.holds);
	i = Image{};
}

// Upload thread.
void Textures::upload(const std::shared_ptr<Client> &client, const Source &source) {
	const int64_t start = now_us();
	wlr_buffer *buffer = source.buffer;
	const int width = buffer->width, height = buffer->height;
	Image *image = nullptr;
	{
		std::lock_guard lock(client->mutex);
		for (int i = 0; i < int(client->images.size()) && !image; i++) {
			if (i != client->front && client->images[i].readers == 0) image = &client->images[i];
		}
		// Nobody else touches an image that is neither in front nor read.
		if (image && (!source.pixels || image->width != width || image->height != height)) wipe(*image);
	}
	bool ok = image != nullptr, kept = false;
	if (ok) {
		const bool made = !image->name;
		if (made) glGenTextures(1, &image->name);
		glBindTexture(GL_TEXTURE_2D, image->name);
		if (source.pixels) {
			glPixelStorei(GL_UNPACK_ROW_LENGTH, GLint(source.stride / 4));
			if (made) glTexImage2D(GL_TEXTURE_2D, 0, GL_BGRA_EXT, width, height, 0, GL_BGRA_EXT, GL_UNSIGNED_BYTE, source.pixels);
			else glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, width, height, GL_BGRA_EXT, GL_UNSIGNED_BYTE, source.pixels);
		} else {
			image->shared = gpu_.import(source.dmabuf);
			ok = image->shared != EGL_NO_IMAGE_KHR;
			if (ok) {
				Gpu::bind_image(image->shared);
				image->holds = buffer;
				kept = true;
			}
		}
		image->width = width;
		image->height = height;
		ok = ok && glGetError() == GL_NO_ERROR;
	}
	if (ok) {
		glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
		glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
		glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
		glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
		GLsync done = glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
		glFlush();
		std::lock_guard lock(client->mutex);
		if (image->ready) glDeleteSync(image->ready);
		image->ready = done;
		client->front = int(image - client->images.data());
		client->fresh = true;
	}
	glBindTexture(GL_TEXTURE_2D, 0);
	// GL has copied the pixels when glTexSubImage2D returns.
	if (!kept) release(buffer);
	upload_us_ += now_us() - start;
	uploads_++;
	main_.post([this, client, serial = source.serial, width, height, ok] {
		if (find(client->id) != client) return; // forgotten meanwhile
		if (ok) events_.ready(client->id, serial, width, height);
		else events_.shown(client->id); // nothing to wait for
		const int64_t now = now_us();
		if (now - log_at_ < 1000000) return;
		const int count = uploads_.exchange(0);
		if (count) wlr_log(WLR_DEBUG, "bridge: %d client pictures, %.1f ms each", count, upload_us_.exchange(0) / 1000.0 / count);
		log_at_ = now;
	});
}

bool Textures::frame(int64_t id, FlutterOpenGLTexture *out) {
	auto client = find(uint32_t(id));
	if (!client) return false;
	std::lock_guard lock(client->mutex);
	if (client->front < 0) return false;
	Image &i = client->images[client->front];
	if (i.ready) glWaitSync(i.ready, 0, GL_TIMEOUT_IGNORED);
	i.readers++;
	*out = FlutterOpenGLTexture{
		.target = GL_TEXTURE_2D,
		.name = i.name,
		.format = GL_RGBA8,
		.user_data = new Reading{this, client, client->front},
		.destruction_callback = [](void *data) {
			std::unique_ptr<Reading> r(static_cast<Reading *>(data));
			std::lock_guard lock(r->client->mutex);
			r->client->images[r->image].readers--;
			if (!r->client->gone) return;
			r->textures->uploader(r->client->id).post([t = r->textures, client = r->client] {
				std::lock_guard lock(client->mutex);
				t->wipe_unread(*client);
			});
		},
		.width = size_t(i.width),
		.height = size_t(i.height),
	};
	if (client->fresh) {
		client->fresh = false;
		main_.post([this, id] { events_.shown(uint32_t(id)); });
	}
	return true;
}

} // namespace klara
