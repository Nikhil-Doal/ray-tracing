#include "bvh.h"
#include <algorithm>
#include <limits>
#include <numeric>
#include <stdexcept>

namespace {

constexpr int kBins = 16;               // candidate split planes per axis = kBins - 1
constexpr double kTraversalCost = 1.0;  // one node visit, in units of one primitive test
constexpr int kMaxSahDepth = 40;        // deeper than this, split at the median (see below)

double centroid(const AABB &b, int axis) { return 0.5 * (b.minimum[axis] + b.maximum[axis]); }

// Bin of a centroid coordinate. Out-of-range values and NaNs land in an end bin instead of
// becoming an undefined float->int conversion.
int bin_of(double c, double lo, double scale) {
  const double t = (c - lo) * scale;
  if (!(t > 0.0)) return 0;
  if (t >= kBins) return kBins - 1;
  return static_cast<int>(t);
}

struct Bin {
  AABB box = AABB::empty();
  uint32_t count = 0;
};

class SahBuilder {
public:
  SahBuilder(const std::vector<AABB> &boxes, int max_leaf, BVHBuildResult &out)
      : boxes_(boxes), max_leaf_(static_cast<uint32_t>(std::clamp(max_leaf, 1, 65535))), out_(out) {}

  // Builds the subtree over out_.order[begin, end) and returns the index of its root node.
  uint32_t build(uint32_t begin, uint32_t end, int depth) {
    const uint32_t index = static_cast<uint32_t>(out_.nodes.size());
    out_.nodes.emplace_back();  // claim the slot now; this node's children go right after it
    out_.max_depth = std::max(out_.max_depth, depth);

    AABB bounds = AABB::empty(), centroid_bounds = AABB::empty();
    for (uint32_t i = begin; i < end; ++i) {
      const AABB &b = boxes_[out_.order[i]];
      bounds.grow(b);
      centroid_bounds.grow(b.centroid());
    }
    out_.nodes[index].box = bounds;  // by index, never by reference: emplace_back can reallocate
    const uint32_t n = end - begin;

    // Find the cheapest split over all three axes. The SAH prices a split as
    //   traversal + (area_left * count_left + area_right * count_right) / area_parent
    // in units of one primitive test: a ray that hits the parent box hits a child box with
    // probability (child area / parent area). Instead of trying a plane at every primitive,
    // centroids go into kBins buckets and only the kBins - 1 planes between buckets are tried.
    int best_axis = -1, best_plane = -1;
    double best_sum = std::numeric_limits<double>::infinity();
    for (int axis = 0; axis < 3; ++axis) {
      const double lo = centroid_bounds.minimum[axis], hi = centroid_bounds.maximum[axis];
      if (!(hi > lo)) continue;  // every centroid has the same coordinate here: no split possible
      const double scale = kBins / (hi - lo);
      Bin bins[kBins];
      for (uint32_t i = begin; i < end; ++i) {
        const AABB &b = boxes_[out_.order[i]];
        Bin &bin = bins[bin_of(centroid(b, axis), lo, scale)];
        bin.box.grow(b);
        ++bin.count;
      }
      // One sweep from the right gives the right-hand side of every plane, one from the left
      // finishes the sum: O(kBins) per axis instead of O(kBins^2).
      double right_sum[kBins - 1];
      uint32_t right_count[kBins - 1];
      AABB acc = AABB::empty();
      uint32_t count = 0;
      for (int k = kBins - 1; k > 0; --k) {
        acc.grow(bins[k].box);
        count += bins[k].count;
        right_sum[k - 1] = count * acc.half_area();
        right_count[k - 1] = count;
      }
      acc = AABB::empty();
      count = 0;
      for (int k = 0; k < kBins - 1; ++k) {  // plane k sits between bin k and bin k + 1
        acc.grow(bins[k].box);
        count += bins[k].count;
        if (count == 0 || right_count[k] == 0) continue;  // one side empty: not a real split
        const double sum = count * acc.half_area() + right_sum[k];
        if (sum < best_sum) {
          best_sum = sum;
          best_axis = axis;
          best_plane = k;
        }
      }
    }

    const double parent_area = bounds.half_area();
    const double split_cost = (best_axis >= 0 && parent_area > 0.0) ? kTraversalCost + best_sum / parent_area : std::numeric_limits<double>::infinity();
    const double leaf_cost = n;  // test every primitive in it

    // A small node becomes a leaf unless splitting is cheaper. Bigger nodes are always split,
    // so no leaf ever holds more than max_leaf_ primitives.
    if (n == 1 || (n <= max_leaf_ && split_cost >= leaf_cost)) {
      out_.nodes[index].offset = begin;
      out_.nodes[index].count = static_cast<uint16_t>(n);
      return index;
    }

    int axis;
    uint32_t mid;
    if (best_axis < 0 || depth >= kMaxSahDepth) {
      // No usable SAH split (every centroid coincides, e.g. duplicated geometry), or the tree is
      // already very deep: split at the object median along the widest axis. Halving the count
      // bounds the remaining depth, which keeps every path within BVH::kStackSize.
      const Vec3 extent = centroid_bounds.maximum - centroid_bounds.minimum;
      axis = (extent.x >= extent.y && extent.x >= extent.z) ? 0 : (extent.y >= extent.z ? 1 : 2);
      mid = begin + n / 2;
      std::nth_element(out_.order.begin() + begin, out_.order.begin() + mid, out_.order.begin() + end, [&](uint32_t a, uint32_t b) { return centroid(boxes_[a], axis) < centroid(boxes_[b], axis); });
    } else {
      axis = best_axis;
      const double lo = centroid_bounds.minimum[axis];
      const double scale = kBins / (centroid_bounds.maximum[axis] - lo);
      // The same bin_of() as the binning above, so both sides are guaranteed to be non-empty.
      const auto split = std::partition(out_.order.begin() + begin, out_.order.begin() + end, [&](uint32_t p) {
        return bin_of(centroid(boxes_[p], axis), lo, scale) <= best_plane;
      });
      mid = static_cast<uint32_t>(split - out_.order.begin());
    }

    out_.nodes[index].axis = static_cast<uint8_t>(axis);
    build(begin, mid, depth + 1);  // first child is always node index + 1
    const uint32_t second = build(mid, end, depth + 1);
    out_.nodes[index].offset = second;
    out_.nodes[index].count = 0;
    return index;
  }

private:
  const std::vector<AABB> &boxes_;
  uint32_t max_leaf_;
  BVHBuildResult &out_;
};

}  // namespace

BVHBuildResult build_bvh_sah(const std::vector<AABB> &boxes, int max_leaf_size) {
  BVHBuildResult out;
  if (boxes.empty()) return out;
  if (boxes.size() >= std::numeric_limits<uint32_t>::max())
    throw std::length_error("build_bvh_sah: too many primitives for 32-bit indices");
  out.order.resize(boxes.size());
  std::iota(out.order.begin(), out.order.end(), 0u);
  out.nodes.reserve(boxes.size());  // leaves of 1-4 primitives need about n/2 to n nodes
  SahBuilder(boxes, max_leaf_size, out).build(0, static_cast<uint32_t>(boxes.size()), 0);
  return out;
}

BVH::BVH(const std::vector<std::shared_ptr<Hittable>> &objects) {
  std::vector<AABB> boxes;
  std::vector<std::shared_ptr<Hittable>> bounded;
  boxes.reserve(objects.size());
  bounded.reserve(objects.size());
  for (const auto &obj : objects) {
    if (!obj) continue;
    AABB box;
    if (obj->bounding_box(box) && box.is_finite()) {
      boxes.push_back(box);
      bounded.push_back(obj);
    } else {
      unbounded_.push_back(obj);  // no usable box: can't live in the tree
    }
  }

  BVHBuildResult built = build_bvh_sah(boxes);
  if (built.max_depth >= kStackSize) throw std::length_error("BVH: tree deeper than the traversal stack");
  nodes_ = std::move(built.nodes);
  max_depth_ = built.max_depth;
  prims_.reserve(bounded.size());
  for (uint32_t i : built.order) prims_.push_back(std::move(bounded[i]));
}

bool BVH::hit(const Ray &ray, double t_min, double t_max, HitRecord &rec) const {
  bool hit_anything = false;
  double closest = t_max;
  HitRecord tmp;  // a primitive may write to its record and still report a miss

  for (const auto &obj : unbounded_) {
    if (obj->hit(ray, t_min, closest, tmp)) {
      hit_anything = true;
      closest = tmp.t;
      rec = tmp;
    }
  }
  if (nodes_.empty()) return hit_anything;

  const Vec3 inv_dir(1.0 / ray.direction.x, 1.0 / ray.direction.y, 1.0 / ray.direction.z);
  const bool dir_negative[3] = {inv_dir.x < 0.0, inv_dir.y < 0.0, inv_dir.z < 0.0};

  uint32_t stack[kStackSize];  // at most one pending node per level of the current path
  int top = 0;
  uint32_t current = 0;
  while (true) {
    const BVHFlatNode &node = nodes_[current];
    // Tested against `closest`, which shrinks as hits are found, so boxes behind the nearest
    // hit so far are skipped without being opened.
    if (node.box.hit(ray.origin, inv_dir, t_min, closest)) {
      if (node.count > 0) {
        for (uint32_t i = node.offset; i < node.offset + node.count; ++i) {
          if (prims_[i]->hit(ray, t_min, closest, tmp)) {
            hit_anything = true;
            closest = tmp.t;
            rec = tmp;
          }
        }
        if (top == 0) break;
        current = stack[--top];
      } else if (dir_negative[node.axis]) {
        // The ray travels toward -axis, so the second child (the high side) is nearer: visit
        // it first, and its hits shrink `closest` before the first child is even tested.
        stack[top++] = current + 1;
        current = node.offset;
      } else {
        stack[top++] = node.offset;
        current = current + 1;
      }
    } else {
      if (top == 0) break;
      current = stack[--top];
    }
  }
  return hit_anything;
}

bool BVH::bounding_box(AABB &output_box) const {
  if (nodes_.empty() || !unbounded_.empty()) return false;
  output_box = nodes_[0].box;
  return true;
}