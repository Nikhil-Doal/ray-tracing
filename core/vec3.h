// define a 3d vector class
// Header-only constexpr Vec3 so vector math inlines across translation units without LTO.
#pragma once
#include <cmath>
#include "../utils/math_utils.h"

class Vec3 {  // keep `class`, not `struct`: MSVC mangles the two differently
public:
  double x = 0.0, y = 0.0, z = 0.0;

  constexpr Vec3() = default;
  constexpr Vec3(double x_, double y_, double z_) : x(x_), y(y_), z(z_) {}

  constexpr Vec3 operator+(const Vec3 &v) const { return {x + v.x, y + v.y, z + v.z}; }
  constexpr Vec3 operator-(const Vec3 &v) const { return {x - v.x, y - v.y, z - v.z}; }
  constexpr Vec3 operator-() const { return {-x, -y, -z}; }
  constexpr Vec3 operator*(double t) const { return {x * t, y * t, z * t}; }
  constexpr Vec3 operator/(double t) const { return {x / t, y / t, z / t}; }
  constexpr Vec3 operator*(const Vec3 &v) const { return {x * v.x, y * v.y, z * v.z}; }
  Vec3 &operator+=(const Vec3 &v) { x += v.x; y += v.y; z += v.z; return *this; }
  Vec3 &operator*=(const Vec3 &v) { x *= v.x; y *= v.y; z *= v.z; return *this; }
  Vec3 &operator*=(double t) { x *= t; y *= t; z *= t; return *this; }

  constexpr double dot(const Vec3 &v) const { return x * v.x + y * v.y + z * v.z; }
  constexpr Vec3 cross(const Vec3 &v) const {
    return {y * v.z - z * v.y, z * v.x - x * v.z, x * v.y - y * v.x};
  }
  double norm() const { return std::sqrt(dot(*this)); }
  Vec3 normalize() const {
    const double n = norm();
    return n < 1e-12 ? Vec3{} : *this / n;
  }

  static Vec3 random() { return {random_double(), random_double(), random_double()}; }
  static Vec3 random(double lo, double hi) {
    return {random_double(lo, hi), random_double(lo, hi), random_double(lo, hi)};
  }

  constexpr double operator[](int i) const { return i == 0 ? x : (i == 1 ? y : z); }
  double &operator[](int i) { return i == 0 ? x : (i == 1 ? y : z); }
};

constexpr Vec3 operator*(double t, const Vec3 &v) { return v * t; }

inline Vec3 reflect(const Vec3 &v, const Vec3 &n) { return v - n * (v.dot(n) * 2); }

inline Vec3 refract(const Vec3 &uv, const Vec3 &n, double etai_over_etat) {
  const double cos_theta = std::fmin(n.dot(uv * -1), 1.0);
  const Vec3 r_out_perp = (uv + n * cos_theta) * etai_over_etat;
  const Vec3 r_out_parallel = n * -std::sqrt(std::fabs(1.0 - r_out_perp.dot(r_out_perp)));
  return r_out_parallel + r_out_perp;
}

inline Vec3 random_in_unit_disk() {
  while (true) {
    const Vec3 p(random_double() * 2 - 1, random_double() * 2 - 1, 0);
    if (p.dot(p) < 1) return p;
  }
}