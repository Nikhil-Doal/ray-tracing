// tests/regression_tests.cpp
// Regression tests for the Section 2 fixes. Each check has an exact expected answer, so a
// failure means a real bug, not noise. No framework needed: returns non-zero on any failure.
#include <cmath>
#include <cstdio>
#include <memory>
#include <set>
#include <string>
#include "core/hittable.h"
#include "core/ray.h"
#include "core/vec3.h"
#include "lights/area_light.h"
#include "lights/directional_light.h"
#include "materials/diffuse_light.h"
#include "materials/lambertian.h"
#include "materials/metal.h"
#include "objects/hittable_list.h"
#include "objects/sphere.h"
#include "renderer/renderer.h"
#include "scenes/scene_registry.h"
#include "textures/solid_color.h"

namespace {

int g_failures = 0;

void check(bool ok, const char *name, double got, double want) {
  std::printf("[%s] %-46s got %.4f, want %.4f\n", ok ? "PASS" : "FAIL", name, got, want);
  if (!ok) ++g_failures;
}

std::shared_ptr<Lambertian> lambert(double a) {
  return std::make_shared<Lambertian>(std::make_shared<SolidColor>(Vec3(a, a, a)));
}

double average_radiance(const Ray &r, const Hittable &world, const LightList &lights, int n) {
  double sum = 0.0;
  for (int i = 0; i < n; ++i) sum += ray_color(r, world, lights, 8, -1.0).y;
  return sum / n;
}

}  // namespace

int main() {
  // 2.1: the registration macro used to be an ODR violation; on GCC only one scene survived.
  {
    const auto names = SceneRegistry::list();
    const std::set<std::string> have(names.begin(), names.end());
    int missing = 0;
    for (const char *n : {"random_spheres", "normal_map_test", "sponza", "san_miguel", "test"})
      if (!have.count(n)) { std::printf("       scene not registered: %s\n", n); ++missing; }
    check(missing == 0, "2.1 all scenes registered (missing count)", missing, 0);
  }

  // 2.2: scenes pass the direction light TRAVELS; a floor must be lit, a ceiling must not.
  {
    HittableList empty;
    LightList lights{std::make_shared<DirectionalLight>(Vec3(0.3, -2.0, -0.5), Vec3(1, 1, 1), 1.0)};
    auto mat = lambert(1.0);
    HitRecord rec;
    rec.point = Vec3(0, 0, 0);
    rec.front_face = true;
    rec.mat = mat.get();
    const Ray in(Vec3(0, 1, 1), Vec3(0, -1, -1));
    rec.normal = Vec3(0, -1, 0);
    const double ceiling = direct_light(in, rec, empty, lights).x;
    rec.normal = Vec3(0, 1, 0);
    const double floor = direct_light(in, rec, empty, lights).x;
    check(ceiling == 0.0, "2.2 directional light: ceiling stays dark", ceiling, 0.0);
    check(floor > 0.1, "2.2 directional light: floor is lit (> 0.1)", floor, 0.1);
  }

  // 2.3: delta lights are never MIS-weighted. Floor a=0.5, E=2 straight down, black sky.
  {
    g_sky_texture = std::make_shared<SolidColor>(Vec3(0, 0, 0));
    HittableList world;
    world.add(std::make_shared<Sphere>(Vec3(0, -1000, 0), 1000.0, lambert(0.5)));
    LightList lights{std::make_shared<DirectionalLight>(Vec3(0, -1, 0), Vec3(1, 1, 1), 2.0)};
    const Ray cam(Vec3(3, 1, 0), Vec3(-3, -1, 0).normalize());
    const double got = average_radiance(cam, world, lights, 20000), want = 0.5 / PI * 2.0;
    check(std::fabs(got - want) < 0.003, "2.3 directional light, no MIS weight", got, want);
    g_sky_texture = nullptr;
  }

  // 2.4: a perfect mirror gets no diffuse NEE; it shows only the reflected (gradient) sky.
  {
    HittableList world;
    world.add(std::make_shared<Sphere>(Vec3(0, -1000, 0), 1000.0,
        std::make_shared<Metal>(std::make_shared<SolidColor>(Vec3(1, 1, 1)), 0.0)));
    LightList lights{std::make_shared<DirectionalLight>(Vec3(0, -1, 0), Vec3(1, 1, 1), 1.0)};
    const Ray cam(Vec3(1, 1, 0), Vec3(-1, -1, 0).normalize());
    const double got = ray_color(cam, world, lights, 8, -1.0).x;
    const double t = 0.5 * (std::sqrt(0.5) + 1.0), want = (1 - t) + 0.5 * t;
    check(std::fabs(got - want) < 1e-3, "2.4 mirror shows only the reflected sky", got, want);
  }

  // 2.5: sphere light r=1 at height 4. Sampler irradiance must match pi*sin^2(theta_max), and
  //      a full render of an a=0.5 floor under an emissive sphere must read a*Le*sin^2 = 0.3125.
  {
    SphereAreaLight light(Vec3(0, 4, 0), 1.0, Vec3(1, 1, 1), 1.0);
    const Vec3 p(0, 0, 0), n(0, 1, 0);
    double sum = 0.0;
    const int N = 1000000;
    for (int i = 0; i < N; ++i) {
      const LightSample ls = light.sample(p);
      if (ls.pdf <= 0) continue;
      const double c = n.dot((ls.point - p).normalize());
      if (c > 0) sum += ls.emission.x * c / ls.pdf;
    }
    const double ratio = (sum / N) / (PI / 16.0);
    check(std::fabs(ratio - 1.0) < 0.01, "2.5 sphere-light sampler / analytic", ratio, 1.0);

    g_sky_texture = std::make_shared<SolidColor>(Vec3(0, 0, 0));
    HittableList world;
    world.add(std::make_shared<Sphere>(Vec3(0, -1000, 0), 1000.0, lambert(0.5)));
    world.add(std::make_shared<Sphere>(Vec3(0, 4, 0), 1.0, std::make_shared<DiffuseLight>(Vec3(10, 10, 10))));
    LightList lights{std::make_shared<SphereAreaLight>(Vec3(0, 4, 0), 1.0, Vec3(1, 1, 1), 10.0)};
    const Ray cam(Vec3(3, 1, 0), Vec3(-3, -1, 0).normalize());
    const double got = average_radiance(cam, world, lights, 400000);
    check(std::fabs(got - 0.3125) < 0.005, "2.5 floor under a sphere light (full render)", got, 0.3125);
    g_sky_texture = nullptr;
  }

  // 2.8: the sphere's tangent must be perpendicular to its normal.
  {
    Sphere s(Vec3(0, 0, 0), 1.0, lambert(0.5));
    double worst = 0.0;
    for (int i = 0; i < 4000; ++i) {
      const Vec3 o = Vec3(random_double(-1, 1), random_double(-1, 1), random_double(-1, 1)).normalize() * 5.0;
      const Ray r(o, (Vec3(0, 0, 0) - o).normalize() + Vec3::random(-0.1, 0.1));
      HitRecord rec;
      if (s.hit(r, 0.001, 1e9, rec) && rec.has_tbn)
        worst = std::fmax(worst, std::fabs(rec.tangent.dot(rec.point.normalize())));
    }
    check(worst < 1e-9, "2.8 sphere tangent is perpendicular (max |T.N|)", worst, 0.0);
  }

  std::printf("%s: %d failure(s)\n", g_failures ? "FAILED" : "ALL PASSED", g_failures);
  return g_failures ? 1 : 0;
}