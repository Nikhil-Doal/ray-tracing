// tests/bvh_tests.cpp
// The SAH BVH must give exactly the answer that testing every object gives: same hit or miss,
// same t, on every ray. Then checks the tree itself. No framework: non-zero exit on failure.
#include <cmath>
#include <cstdio>
#include <memory>
#include <random>
#include <vector>
#include "materials/lambertian.h"
#include "objects/bvh.h"
#include "objects/hittable_list.h"
#include "objects/sphere.h"
#include "objects/triangle.h"
#include "textures/solid_color.h"

namespace {

int g_failures = 0;

void check(bool ok, const char *name, double got, double want) {
  std::printf("[%s] %-50s got %.6g, want %.6g\n", ok ? "PASS" : "FAIL", name, got, want);
  if (!ok) ++g_failures;
}

// Seeded, and only the raw mt19937_64 output is used (portable), so every run on every
// platform tests the same scene and the same rays.
struct Rng {
  std::mt19937_64 gen{20261205};
  double operator()() { return double(gen() >> 11) * (1.0 / 9007199254740992.0); }  // [0, 1)
  double range(double lo, double hi) { return lo + (hi - lo) * (*this)(); }
  Vec3 vec(double lo, double hi) { return Vec3(range(lo, hi), range(lo, hi), range(lo, hi)); }
  Vec3 unit() {
    while (true) {
      const Vec3 p = vec(-1, 1);
      const double l2 = p.dot(p);
      if (l2 > 1e-6 && l2 <= 1) return p / std::sqrt(l2);
    }
  }
};

// A primitive with no bounding box: the BVH must keep it out of the tree and still test it.
struct InfiniteFloor : Hittable {
  double y;
  std::shared_ptr<Material> mat;
  InfiniteFloor(double y_, std::shared_ptr<Material> m) : y(y_), mat(std::move(m)) {}
  bool hit(const Ray &r, double t_min, double t_max, HitRecord &rec) const override {
    if (r.direction.y == 0) return false;
    const double t = (y - r.origin.y) / r.direction.y;
    if (t < t_min || t > t_max) return false;
    rec.t = t;
    rec.point = r.at(t);
    rec.mat = mat.get();
    rec.set_face_normal(r, Vec3(0, 1, 0));
    return true;
  }
  bool bounding_box(AABB &) const override { return false; }
};

// A square in a z = const plane whose bounding box has exactly zero thickness in z. Triangles
// pad their boxes, so this is the object that checks the slab test still accepts a flat box.
struct FlatSquare : Hittable {
  Vec3 lo;
  double size;
  std::shared_ptr<Material> mat;
  FlatSquare(const Vec3 &lo_, double size_, std::shared_ptr<Material> m) : lo(lo_), size(size_), mat(std::move(m)) {}
  bool hit(const Ray &r, double t_min, double t_max, HitRecord &rec) const override {
    if (r.direction.z == 0) return false;
    const double t = (lo.z - r.origin.z) / r.direction.z;
    if (t < t_min || t > t_max) return false;
    const Vec3 p = r.at(t);
    if (p.x < lo.x || p.x > lo.x + size || p.y < lo.y || p.y > lo.y + size) return false;
    rec.t = t;
    rec.point = p;
    rec.mat = mat.get();
    rec.set_face_normal(r, Vec3(0, 0, 1));
    return true;
  }
  bool bounding_box(AABB &box) const override {
    box = AABB(lo, Vec3(lo.x + size, lo.y + size, lo.z));  // zero thickness in z, on purpose
    return true;
  }
};

bool contains(const AABB &outer, const AABB &inner) {
  for (int a = 0; a < 3; ++a)
    if (inner.minimum[a] < outer.minimum[a] || inner.maximum[a] > outer.maximum[a]) return false;
  return true;
}

// Every primitive in exactly one leaf, leaves of 1..4, children inside parents, depth bound.
// Returns the number of violations.
int structure_errors(const BVHBuildResult &b, const std::vector<AABB> &boxes) {
  int errors = 0;
  std::vector<int> seen(boxes.size(), 0);
  for (uint32_t i : b.order) ++seen.at(i);
  for (int s : seen) errors += (s != 1);
  size_t in_leaves = 0;
  for (size_t i = 0; i < b.nodes.size(); ++i) {
    const BVHFlatNode &n = b.nodes[i];
    if (n.count > 0) {
      errors += (n.count > 4);
      in_leaves += n.count;
      for (uint32_t k = n.offset; k < n.offset + n.count; ++k) errors += !contains(n.box, boxes[b.order[k]]);
    } else {
      errors += (n.offset <= i + 1 || n.offset >= b.nodes.size());
      if (i + 1 < b.nodes.size()) errors += !contains(n.box, b.nodes[i + 1].box);
      if (n.offset < b.nodes.size()) errors += !contains(n.box, b.nodes[n.offset].box);
    }
  }
  errors += (in_leaves != boxes.size());
  errors += (b.max_depth >= BVH::kStackSize);
  return errors;
}

}  // namespace

int main() {
  Rng rng;
  auto mat = std::make_shared<Lambertian>(std::make_shared<SolidColor>(Vec3(0.5, 0.5, 0.5)));

  // A deliberately awkward scene: triangles of very different sizes (some flat on an axis), 64
  // copies of one triangle (identical centroids), spheres, a huge sphere, squares with
  // zero-thickness boxes, and an object with no bounding box.
  std::vector<std::shared_ptr<Hittable>> objects;
  for (int i = 0; i < 2500; ++i) {
    const Vec3 c = rng.vec(-20, 20);
    const double s = std::pow(10.0, rng.range(-1.5, 0.5));
    if (i % 10 == 0) {  // flat in y
      const double y = c.y;
      objects.push_back(std::make_shared<Triangle>(Vec3(c.x - s, y, c.z), Vec3(c.x + s, y, c.z - s), Vec3(c.x, y, c.z + s), mat));
    } else {
      objects.push_back(std::make_shared<Triangle>(c + rng.unit() * s, c + rng.unit() * s, c + rng.unit() * s, mat));
    }
  }
  for (int i = 0; i < 64; ++i)
    objects.push_back(std::make_shared<Triangle>(Vec3(1, 2, 3), Vec3(2, 2, 3), Vec3(1, 3, 3.5), mat));
  for (int i = 0; i < 250; ++i)
    objects.push_back(std::make_shared<Sphere>(rng.vec(-20, 20), rng.range(0.05, 2.0), mat));
  for (int i = 0; i < 40; ++i) objects.push_back(std::make_shared<FlatSquare>(rng.vec(-20, 20), rng.range(0.5, 3.0), mat));
  for (int i = 0; i < 8; ++i)  // far from everything, so each ends up alone in a flat leaf
    objects.push_back(std::make_shared<FlatSquare>(Vec3(-20 + 5 * i, -20 + 5 * i, 60 + 10 * i), 2.0, mat));
  objects.push_back(std::make_shared<Sphere>(Vec3(0, -1030, 0), 1000.0, mat));
  objects.push_back(std::make_shared<InfiniteFloor>(-40.0, mat));

  HittableList brute;  // tests every object on every ray
  for (const auto &o : objects) brute.add(o);
  const BVH bvh(objects);

  // 1. Same answer as brute force on every ray: random rays, rays aimed at objects, and rays
  //    along the axes (1/0 = inf in the slab test).
  {
    std::vector<Ray> rays;
    for (int i = 0; i < 30000; ++i) rays.emplace_back(rng.vec(-30, 30), rng.unit());
    for (int i = 0; i < 20000; ++i) {
      AABB box;
      objects[i % (objects.size() - 2)]->bounding_box(box);
      const Vec3 o = rng.vec(-30, 30);
      rays.emplace_back(o, (box.centroid() - o).normalize());
    }
    const Vec3 axes[6] = {Vec3(1, 0, 0), Vec3(-1, 0, 0), Vec3(0, 1, 0), Vec3(0, -1, 0), Vec3(0, 0, 1), Vec3(0, 0, -1)};
    for (int i = 0; i < 6000; ++i) rays.emplace_back(rng.vec(-25, 25), axes[i % 6]);

    int mismatches = 0, hits = 0;
    for (const Ray &r : rays) {
      HitRecord a, b;
      const bool ha = brute.hit(r, 0.001, 1e30, a);
      const bool hb = bvh.hit(r, 0.001, 1e30, b);
      hits += ha;
      if (ha != hb || (ha && std::fabs(a.t - b.t) > 1e-9 * std::fmax(1.0, a.t))) ++mismatches;
    }
    check(mismatches == 0, "4.1 BVH == brute force (mismatching rays)", mismatches, 0);
    check(hits > 20000, "4.1 rays that hit something (sanity)", hits, 20000);
  }

  // 2. Tree structure, on the boxes the BVH was built from.
  {
    std::vector<AABB> boxes;
    for (const auto &o : objects) {
      AABB b;
      if (o->bounding_box(b)) boxes.push_back(b);
    }
    const BVHBuildResult built = build_bvh_sah(boxes);
    check(structure_errors(built, boxes) == 0, "4.2 tree structure (violations)", structure_errors(built, boxes), 0);
    const BVHBuildResult again = build_bvh_sah(boxes);
    bool same = again.order == built.order && again.nodes.size() == built.nodes.size();
    for (size_t i = 0; same && i < built.nodes.size(); ++i)
      same = again.nodes[i].offset == built.nodes[i].offset && again.nodes[i].count == built.nodes[i].count;
    check(same, "4.2 deterministic (same boxes -> same tree)", same, 1);
    check(bvh.unbounded().size() == 1, "4.2 unbounded object kept out of the tree", (double)bvh.unbounded().size(), 1);
  }

  // 3. Degenerate inputs.
  {
    const std::vector<AABB> same_box(1000, AABB(Vec3(0, 0, 0), Vec3(1, 1, 1)));
    const BVHBuildResult dup = build_bvh_sah(same_box);
    check(structure_errors(dup, same_box) == 0 && dup.max_depth <= 10, "4.3 1000 identical boxes: small leaves, depth <= 10",
          dup.max_depth, 10);
    check(build_bvh_sah({}).nodes.empty(), "4.3 no boxes -> no nodes", 0, 0);
    const BVH empty_bvh({});
    HitRecord rec;
    AABB box;
    check(!empty_bvh.hit(Ray(Vec3(0, 0, 0), Vec3(0, 0, 1)), 0.001, 1e30, rec) && !empty_bvh.bounding_box(box),
          "4.3 empty BVH: no hits, no box", 0, 0);
  }

  // 4. The SAH actually drives the splits (a broken cost makes the builder silently fall back
  //    to median splits, which still pass every test above).
  {
    const std::vector<AABB> two = {AABB(Vec3(0, 0, 0), Vec3(1, 1, 1)), AABB(Vec3(10, 10, 10), Vec3(11, 11, 11))};
    check(build_bvh_sah(two).nodes.size() == 3, "4.4 two far-apart boxes get split (node count)",
          (double)build_bvh_sah(two).nodes.size(), 3);
    // Three boxes close together and one far away: the far one must end up alone in a leaf.
    const std::vector<AABB> outlier = {AABB(Vec3(0, 0, 0), Vec3(1, 1, 1)), AABB(Vec3(1, 0, 0), Vec3(2, 1, 1)),
                                       AABB(Vec3(0, 1, 0), Vec3(1, 2, 1)), AABB(Vec3(50, 50, 50), Vec3(51, 51, 51))};
    const BVHBuildResult b = build_bvh_sah(outlier);
    int far_leaf_count = -1;
    for (const BVHFlatNode &n : b.nodes)
      for (uint32_t k = n.offset; n.count > 0 && k < n.offset + n.count; ++k)
        if (b.order[k] == 3) far_leaf_count = n.count;
    check(far_leaf_count == 1, "4.4 an outlier box gets its own leaf (its leaf size)", far_leaf_count, 1);
  }

  std::printf("%s: %d failure(s)\n", g_failures ? "FAILED" : "ALL PASSED", g_failures);
  return g_failures ? 1 : 0;
}