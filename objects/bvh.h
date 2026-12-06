#pragma once
#include <cstdint>
#include <memory>
#include <vector>
#include "../core/hittable.h"
#include "aabb.h"

// One node of a flattened BVH (56 bytes). Nodes are stored depth-first, so an internal node's
// first child is always the very next node (often already in cache) and only the second
// child's index needs storing.
struct BVHFlatNode {
  AABB box;             // bounds of everything below this node
  uint32_t offset = 0;  // leaf: first primitive (in leaf order). internal: index of the second child
  uint16_t count = 0;   // primitives in this leaf; 0 means internal node
  uint8_t axis = 0;     // split axis; traversal visits the child on the ray's side first
};

// Output of the SAH builder. Both backends use it: the CPU BVH below, and the GPU upload in
// cuda_bvh.cuh, so the CPU and the GPU traverse the same tree.
struct BVHBuildResult {
  std::vector<BVHFlatNode> nodes;  // nodes[0] is the root; empty if there were no boxes
  std::vector<uint32_t> order;     // order[k] = input index of the k-th primitive in leaf order
  int max_depth = 0;               // depth of the deepest leaf (root = 0)
};

// Binned surface-area-heuristic build over primitive bounding boxes. Deterministic: the same
// boxes always give the same tree (the old builder picked a random axis at every node).
BVHBuildResult build_bvh_sah(const std::vector<AABB> &boxes, int max_leaf_size = 4);

// CPU BVH over scene objects: a flat node array, an iterative traversal that visits the near
// child first, and one division per ray instead of three per box. Replaces BVHNode, which
// split at the median along a random axis and recursed through a tree of shared_ptrs.
class BVH : public Hittable {
public:
  static constexpr int kStackSize = 64;  // traversal stack; the builder keeps depth below this

  explicit BVH(const std::vector<std::shared_ptr<Hittable>> &objects);

  bool hit(const Ray &ray, double t_min, double t_max, HitRecord &rec) const override;
  bool bounding_box(AABB &output_box) const override;

  const std::vector<std::shared_ptr<Hittable>> &primitives() const { return prims_; }  // leaf order
  const std::vector<std::shared_ptr<Hittable>> &unbounded() const { return unbounded_; }
  const std::vector<BVHFlatNode> &nodes() const { return nodes_; }
  int max_depth() const { return max_depth_; }

private:
  std::vector<BVHFlatNode> nodes_;
  std::vector<std::shared_ptr<Hittable>> prims_;      // objects with a bounding box, in leaf order
  std::vector<std::shared_ptr<Hittable>> unbounded_;  // no usable box: tested on every ray
  int max_depth_ = 0;
};