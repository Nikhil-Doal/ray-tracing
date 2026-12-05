#include "area_light.h"
#include <cmath>
#include <algorithm>

SphereAreaLight::SphereAreaLight(const Vec3 &center, double radius, const Vec3 &color, double intensity) : center(center), radius(radius), color(color), intensity(intensity) {}

LightSample SphereAreaLight::sample(const Vec3 &from) const {
  // sample a random point on the sphere surface - sample cone of directions which is visble (subtended by sphere)
  LightSample ls {};
  const Vec3 pc = center - from;
  const double d2 = pc.dot(pc);
  if (d2 <= radius * radius) { ls.pdf = 0.0; return ls; } // inside light
  const double d = std::sqrt(d2);
  const double sin2 = radius * radius / d2;
  const double one_minus_cos_max = sin2 / (1.0 + std::sqrt(std::max(0.0, 1.0 - sin2)));
  const double omc = random_double() * one_minus_cos_max;
  const double cos_t = 1.0 - omc;
  const double sin_t = std::sqrt(std::max(0.0, omc * (2.0 - omc)));  
  const double phi = 2.0 * PI * random_double();
  ONB onb;
  onb.build_from_w(pc / d);
  const Vec3 wi = onb.local(Vec3(sin_t * std::cos(phi), sin_t * std::sin(phi), cos_t));

  const Vec3 oc = from - center;
  const double b = oc.dot(wi), c = oc.dot(oc) - radius * radius;
  const double t = -b - std::sqrt(std::max(0.0, b * b - c));
  ls.point = from + wi * t;
  ls.normal = (ls.point - center) / radius;
  ls.emission = color * intensity;
  ls.pdf = 1.0 / (2.0 * PI * one_minus_cos_max);  // solid angle, matches pdf() below
  return ls;
}

Vec3 SphereAreaLight::emission(const Vec3 &from, const Vec3 &dir) const {
  return color * intensity;
}

double SphereAreaLight::pdf(const Vec3 &from, const Vec3 &dir) const {
  // check if ray from 'from' in direction 'dir' hits the sphere
  Vec3 oc = from - center;
  double a = dir.dot(dir);
  double b = oc.dot(dir);
  double c = oc.dot(oc) - radius * radius;
  double discriminant = b*b - a*c;
  if (discriminant < 0) return 0.0;

  const double d2 = oc.dot(oc);
  if (d2 <= radius * radius) return 0.0;  // inside the light
  const double sin2 = radius * radius / d2;
  return 1.0 / (2.0 * PI * sin2 / (1.0 + std::sqrt(1.0 - sin2)));
}