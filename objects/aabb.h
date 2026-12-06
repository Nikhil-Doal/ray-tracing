#pragma once
#include <cmath>
#include <limits>
#include <utility>
#include "../core/ray.h"

// Axis-aligned bounding box.
class AABB {
public:
  Vec3 minimum;
  Vec3 maximum;

  AABB() = default;
  AABB(const Vec3 &a, const Vec3 &b) : minimum(a), maximum(b) {}

  // The identity for grow(): growing it by anything gives that thing, so a bounds loop can
  // start from AABB::empty() without special-casing the first element.
  static AABB empty() {
    constexpr double inf = std::numeric_limits<double>::infinity();
    return AABB(Vec3(inf, inf, inf), Vec3(-inf, -inf, -inf));
  }

  void grow(const Vec3 &p) {
    minimum = Vec3(std::fmin(minimum.x, p.x), std::fmin(minimum.y, p.y), std::fmin(minimum.z, p.z));
    maximum = Vec3(std::fmax(maximum.x, p.x), std::fmax(maximum.y, p.y), std::fmax(maximum.z, p.z));
  }
  void grow(const AABB &b) {  // min of minima, max of maxima: growing by an empty box is a no-op
    minimum = Vec3(std::fmin(minimum.x, b.minimum.x), std::fmin(minimum.y, b.minimum.y), std::fmin(minimum.z, b.minimum.z));
    maximum = Vec3(std::fmax(maximum.x, b.maximum.x), std::fmax(maximum.y, b.maximum.y), std::fmax(maximum.z, b.maximum.z));
  }

  Vec3 centroid() const { return (minimum + maximum) * 0.5; }

  // Half the surface area. The SAH only ever compares areas, so the factor 2 doesn't matter.
  // An empty box has negative extents; report 0 rather than a product of negatives.
  double half_area() const {
    const Vec3 d = maximum - minimum;
    if (d.x < 0 || d.y < 0 || d.z < 0) return 0.0;
    return d.x * d.y + d.y * d.z + d.z * d.x;
  }

  bool is_finite() const {
    return std::isfinite(minimum.x) && std::isfinite(minimum.y) && std::isfinite(minimum.z) &&
           std::isfinite(maximum.x) && std::isfinite(maximum.y) && std::isfinite(maximum.z);
  }

  // Slab test with 1/direction precomputed once per ray. The old version divided three times
  // per box, and a ray visits dozens of boxes.
  bool hit(const Vec3 &origin, const Vec3 &inv_dir, double t_min, double t_max) const {
    for (int a = 0; a < 3; ++a) {
      double t0 = (minimum[a] - origin[a]) * inv_dir[a];
      double t1 = (maximum[a] - origin[a]) * inv_dir[a];
      if (inv_dir[a] < 0.0) std::swap(t0, t1);
      t_min = t0 > t_min ? t0 : t_min;  // written this way so a NaN (0 * inf) can never win
      t_max = t1 < t_max ? t1 : t_max;
      if (t_max < t_min) return false;  // '<', not '<=': a box with zero thickness can still be hit
    }
    return true;
  }
};

inline AABB surrounding_box(const AABB &box0, const AABB &box1) {
  AABB b = box0;
  b.grow(box1);
  return b;
}