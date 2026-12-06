#pragma once
#include "cuda_scene.cuh"
#include <vector>
#include <unordered_map>
#include <cstring>
#include <algorithm>
#include <cmath>
#include <iostream>
#include <limits>
#include "../../core/hittable.h"
#include "../../objects/bvh.h"
#include "../../objects/hittable_list.h"
#include "../../objects/sphere.h"
#include "../../objects/triangle.h"
#include "../../objects/rotate.h"
#include "../../materials/material.h"
#include "../../materials/lambertian.h"
#include "../../materials/metal.h"
#include "../../materials/dielectric.h"
#include "../../materials/diffuse_light.h"
#include "../../materials/glossy.h"
#include "../../textures/texture.h"
#include "../../textures/solid_color.h"
#include "../../textures/image_texture.h"

// result of flattening the cpu scene - holds host_side arrays to upload to gpu if availible
struct FlatScene{
  std::vector<GpuPrimitive> primitives;
  std::vector<GpuBVHNode> bvh_nodes;
  std::vector<GpuMaterial> materials;
  std::vector<GpuTexture> textures;
  std::vector<unsigned char> tex_data;
  int root = 0;
};

// texture helpers
inline int register_texture(Texture *tex, std::unordered_map<Texture*, int> &tex_map, std::vector<GpuTexture> &textures, std::vector<unsigned char> &tex_data) {
  if (!tex) return -1;

  // Only ImageTexture gets real texture data, keep SolidColor stays as solid color.
  auto *img = dynamic_cast<ImageTexture*>(tex);
  if (!img || !img->data() || img->width() <= 0 || img->height() <= 0) return -1;

  auto it = tex_map.find(tex);
  if (it != tex_map.end()) return it->second;

  int id = (int)textures.size();
  tex_map[tex] = id;

  GpuTexture gt;
  gt.offset = (int64_t)(tex_data.size() / 3);  // pixel offset
  gt.width  = img->width();
  gt.height = img->height();
  textures.push_back(gt);

  // Append raw RGB bytes.  stbi loads 3 channels (we request 3 in ImageTexture).
  int num_pixels = img->width() * img->height();
  size_t byte_count = num_pixels * 3;
  size_t old_size = tex_data.size();
  tex_data.resize(old_size + byte_count);
  std::memcpy(tex_data.data() + old_size, img->data(), byte_count);

  return id;
}

// convert cpu Material * to a GpuMaterial
inline GpuMaterial convert_material(Material *mat, std::unordered_map<Texture*, int> &tex_map, std::vector<GpuTexture> &textures, std::vector<unsigned char> &tex_data) {
  GpuMaterial m{};
  m.is_emissive = mat->is_emissive();
  m.is_transmissive = mat->is_transmissive();
  m.albedo_tex_id   = -1;
  m.emit_tex_id     = -1;
    
  m.normal_tex_id   = -1;
  m.bump_tex_id     = -1;
  m.normal_map_strength = (float)mat->normal_map_strength;
  m.bump_strength       = (float)mat->bump_strength;
  m.roughness = 0.3f;
  m.specular_strength = 0.0f;

  // Register normal map if present
  if (mat->normal_map) {
    m.normal_tex_id = register_texture(mat->normal_map.get(), tex_map, textures, tex_data);
  }
  // Register bump map if present
  if (mat->bump_map) {
    m.bump_tex_id = register_texture(mat->bump_map.get(), tex_map, textures, tex_data);
  }

  if (auto *lamb = dynamic_cast<Lambertian*>(mat)) {
    m.type = GpuMatType::LAMBERTIAN;
    //try to register texture
    m.albedo_tex_id = register_texture(lamb->albedo.get(), tex_map, textures, tex_data);
    // using dummy HitRecord as fallback
    HitRecord dummy{};
    Vec3 a = lamb -> albedo_at(dummy);
    m.albedo = {(float)a.x, (float)a.y, (float)a.z};
  }

  else if (auto *glossy = dynamic_cast<Glossy*>(mat)) {
    m.type = GpuMatType::GLOSSY;
    m.albedo_tex_id = register_texture(glossy->albedo.get(), tex_map, textures, tex_data);
    HitRecord dummy{};
    Vec3 a = glossy->albedo_at(dummy);
    m.albedo = {(float)a.x, (float)a.y, (float)a.z};
    m.roughness = (float)glossy->roughness;
    m.specular_strength = (float)glossy->specular_strength;
  }
 
  else if (auto *met = dynamic_cast<Metal*>(mat)) {
    m.type = GpuMatType::METAL;
    m.albedo_tex_id = register_texture(met->albedo.get(), tex_map, textures, tex_data);
    HitRecord dummy{};
    Vec3 a = met->albedo_at(dummy);
    m.albedo = {(float)a.x, (float)a.y, (float)a.z};
    m.fuzz   = (float)met->fuzz;
  }

  else if (auto *die = dynamic_cast<Dielectric*>(mat)) {
    m.type = GpuMatType::DIELECTRIC;
    m.ir   = (float)die->ir;
    m.is_transmissive = true;
  } 

  else if (mat->is_emissive()) {
    m.type = GpuMatType::DIFFUSE_LIGHT;

    if (auto *dl = dynamic_cast<DiffuseLight*>(mat)) {
      m.emit_tex_id = register_texture(dl->emit_tex.get(), tex_map, textures, tex_data);
      // Solid fallback
      Vec3 e = dl->emit_tex ? dl->emit_tex->value(0, 0, Vec3(0,0,0)) : Vec3(0,0,0);
      m.emit_color = {(float)e.x, (float)e.y, (float)e.z};
    } else {
      Vec3 e = mat->emit(0, 0, Vec3(0,0,0));
      m.emit_color = {(float)e.x, (float)e.y, (float)e.z};
    }
    m.is_emissive = true;
  }

  else {
    // fallback random lambertian
    m.type   = GpuMatType::LAMBERTIAN;
    m.albedo = {0.5f, 0.5f, 0.5f};
  }

  return m;
}

// get or add a material and return its index
inline int get_or_add_material(Material *mat, std::unordered_map<Material*, int> &mat_map, std::vector<GpuMaterial> &mats, std::unordered_map<Texture*, int> &tex_map, std::vector<GpuTexture> &textures, std::vector<unsigned char> &tex_data) {
  auto it = mat_map.find(mat);
  if (it != mat_map.end()) return it -> second;
  int id = (int) mats.size();
  mats.push_back(convert_material(mat, tex_map, textures, tex_data));
  mat_map[mat] = id;
  return id;
}

// Recursively collect all primitives frm CPU hittable tree into flat array handling BVHNode, HittableList, Sphere, Triangle
inline void collect_primitives(const Hittable *node, std::vector<GpuPrimitive> &primitives, std::unordered_map<Material*, int> &mat_map, std::vector<GpuMaterial> &mats, std::unordered_map<Texture*, int>  &tex_map, std::vector<GpuTexture> &textures, std::vector<unsigned char> &tex_data) {
  if (!node) return;
  if (auto *bvh = dynamic_cast<const BVH*>(node)) {
    for (auto &obj : bvh->primitives()) collect_primitives(obj.get(), primitives, mat_map, mats, tex_map, textures, tex_data);
    for (auto &obj : bvh->unbounded())  collect_primitives(obj.get(), primitives, mat_map, mats, tex_map, textures, tex_data);
  }
  else if (auto *list = dynamic_cast<const HittableList*>(node)) {
    for (auto &obj : list -> objects) collect_primitives(obj.get(), primitives, mat_map, mats, tex_map, textures, tex_data);
  }
  else if (auto *rot = dynamic_cast<const Rotate*>(node)){
    // not applying rotation right now, *just rotate all obj or item vertices for future
    collect_primitives(rot->object.get(), primitives, mat_map, mats, tex_map, textures, tex_data);
  }
  else if (auto *sph = dynamic_cast<const Sphere*>(node)) {
    GpuPrimitive p{};
    p.type = GpuGeomType::SPHERE;
    p.sphere.center = {(float)sph->center.x, (float)sph->center.y, (float)sph->center.z};
    p.sphere.radius = (float)sph->radius;
    p.mat_id = get_or_add_material(sph->mat.get(), mat_map, mats, tex_map, textures, tex_data);
    primitives.push_back(p);
  } 
  else if (auto *tri = dynamic_cast<const Triangle*>(node)) {
    GpuPrimitive p{};
    p.type = GpuGeomType::TRIANGLE;
    p.triangle.v0  = {(float)tri->v0.x,  (float)tri->v0.y,  (float)tri->v0.z};
    p.triangle.v1  = {(float)tri->v1.x,  (float)tri->v1.y,  (float)tri->v1.z};
    p.triangle.v2  = {(float)tri->v2.x,  (float)tri->v2.y,  (float)tri->v2.z};
    p.triangle.uv0 = {(float)tri->uv0.x, (float)tri->uv0.y, 0};
    p.triangle.uv1 = {(float)tri->uv1.x, (float)tri->uv1.y, 0};
    p.triangle.uv2 = {(float)tri->uv2.x, (float)tri->uv2.y, 0};
        // Export per-vertex normals
    p.triangle.has_vertex_normals = tri->has_vertex_normals;
    if (tri->has_vertex_normals) {
      p.triangle.n0 = {(float)tri->n0.x, (float)tri->n0.y, (float)tri->n0.z};
      p.triangle.n1 = {(float)tri->n1.x, (float)tri->n1.y, (float)tri->n1.z};
      p.triangle.n2 = {(float)tri->n2.x, (float)tri->n2.y, (float)tri->n2.z};
    }

    p.mat_id = get_or_add_material(tri->mat.get(), mat_map, mats, tex_map, textures, tex_data);
    primitives.push_back(p);
  }
  // skipping plane as difficult to handle infinite distance : use 2 triangles instead
}

// World-space bounds of a GPU primitive, computed from the float data the GPU intersects.
inline AABB gpu_primitive_box(const GpuPrimitive &p) {
  if (p.type == GpuGeomType::SPHERE) {
    const GpuVec3 &c = p.sphere.center;
    const double r = p.sphere.radius;
    return AABB(Vec3(c.x - r, c.y - r, c.z - r), Vec3(c.x + r, c.y + r, c.z + r));
  }
  AABB box = AABB::empty();
  box.grow(Vec3(p.triangle.v0.x, p.triangle.v0.y, p.triangle.v0.z));
  box.grow(Vec3(p.triangle.v1.x, p.triangle.v1.y, p.triangle.v1.z));
  box.grow(Vec3(p.triangle.v2.x, p.triangle.v2.y, p.triangle.v2.z));
  return box;
}

// double -> float rounded outward, so the float box still contains everything the double one did
inline float round_down(double v) {
  const float f = (float)v;
  return (double)f > v ? std::nextafter(f, -std::numeric_limits<float>::infinity()) : f;
}
inline float round_up(double v) {
  const float f = (float)v;
  return (double)f < v ? std::nextafter(f, std::numeric_limits<float>::infinity()) : f;
}

// One node of the shared SAH tree, in the layout the GPU traversal reads.
inline GpuBVHNode to_gpu_node(const BVHFlatNode &src, int index) {
  GpuBVHNode dst{};
  dst.aabb_min = {round_down(src.box.minimum.x), round_down(src.box.minimum.y), round_down(src.box.minimum.z)};
  dst.aabb_max = {round_up(src.box.maximum.x), round_up(src.box.maximum.y), round_up(src.box.maximum.z)};

  // The GPU slab test rejects zero-thickness boxes (t_max <= t_min), and a flat floor or wall is
  // exactly that, so pad thin boxes the same way the old builder did.
  const float PAD = 1e-3f;
  if (dst.aabb_max.x - dst.aabb_min.x < PAD) { dst.aabb_min.x -= PAD; dst.aabb_max.x += PAD; }
  if (dst.aabb_max.y - dst.aabb_min.y < PAD) { dst.aabb_min.y -= PAD; dst.aabb_max.y += PAD; }
  if (dst.aabb_max.z - dst.aabb_min.z < PAD) { dst.aabb_min.z -= PAD; dst.aabb_max.z += PAD; }

  if (src.count > 0) {  // leaf
    dst.left = dst.right = -1;
    dst.prim_start = (int)src.offset;
    dst.prim_count = (int)src.count;
  } else {              // internal: depth-first layout, first child is the next node
    dst.left = index + 1;
    dst.right = (int)src.offset;
    dst.prim_start = 0;
    dst.prim_count = 0;
  }
  return dst;
}
// Main entry point for cpu to convert full cpu scene into a flat gpu array
inline FlatScene build_flat_scene(const Hittable &cpu_root) {
  FlatScene flat;
  std::unordered_map<Material*, int> mat_map;
  std::unordered_map<Texture*,  int> tex_map;

  // collect all prims and mats
  collect_primitives(&cpu_root, flat.primitives, mat_map, flat.materials, tex_map, flat.textures, flat.tex_data);
  if (flat.primitives.empty()) {
    std::cerr << "no gpu prims collected";
    return flat;
  }

  std::cout << "GPU scene: " << flat.primitives.size() << " primitives, " << flat.materials.size() << " materials, " << flat.textures.size() << " textures (" << flat.tex_data.size() / 1024 << " KB)\n";

  // build flat bvh over collected prims
  // Build the BVH with the same SAH builder the CPU uses, then reorder the primitives into leaf
  // order and convert the nodes to the GPU layout. The GPU traversal code is unchanged.
  std::vector<AABB> boxes;
  boxes.reserve(flat.primitives.size());
  for (const GpuPrimitive &p : flat.primitives) boxes.push_back(gpu_primitive_box(p));
  BVHBuildResult built = build_bvh_sah(boxes);
  std::vector<AABB>().swap(boxes);  // free it before allocating the reordered copy

  std::vector<GpuPrimitive> ordered;
  ordered.reserve(flat.primitives.size());
  for (uint32_t i : built.order) ordered.push_back(flat.primitives[i]);
  flat.primitives.swap(ordered);

  flat.bvh_nodes.resize(built.nodes.size());
  for (size_t i = 0; i < built.nodes.size(); ++i) flat.bvh_nodes[i] = to_gpu_node(built.nodes[i], (int)i);
  flat.root = 0;
  std::cout << "GPU BVH (SAH): " << flat.bvh_nodes.size() << " nodes, depth " << built.max_depth << "\n";
  
  return flat;
}