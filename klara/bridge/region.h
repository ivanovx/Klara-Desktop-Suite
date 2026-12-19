// pixman_region32_t that cleans up after itself.
#pragma once

#include <pixman.h>

namespace klara {

class Region {
 public:
	Region() { pixman_region32_init(&r_); }
	Region(int x, int y, int w, int h) { pixman_region32_init_rect(&r_, x, y, w > 0 ? w : 0, h > 0 ? h : 0); }
	Region(const Region &o) : Region() { *this = o; }
	Region &operator=(const Region &o) {
		pixman_region32_copy(&r_, const_cast<pixman_region32_t *>(&o.r_));
		return *this;
	}
	~Region() { pixman_region32_fini(&r_); }

	void add(const Region &o) { pixman_region32_union(&r_, &r_, const_cast<pixman_region32_t *>(&o.r_)); }
	void add(int x, int y, int w, int h) {
		if (w > 0 && h > 0) pixman_region32_union_rect(&r_, &r_, x, y, w, h);
	}
	void clip(int w, int h) { pixman_region32_intersect_rect(&r_, &r_, 0, 0, w, h); }
	void clear() { pixman_region32_clear(&r_); }
	bool empty() const { return !pixman_region32_not_empty(const_cast<pixman_region32_t *>(&r_)); }
	pixman_box32_t extents() const { return *pixman_region32_extents(const_cast<pixman_region32_t *>(&r_)); }
	const pixman_region32_t *get() const { return &r_; }

 private:
	pixman_region32_t r_;
};

} // namespace klara
