#include "image_texture.h"
#include "../external/stbimagewrite/stb_image.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <iostream>

namespace {
// Exact sRGB EOTF for all 256 byte values, computed once. Replaces 12 pow(x, 2.2) calls per
// bilinear lookup (and is exact, unlike 2.2 on the CPU and x^2 on the GPU).
const std::array<float, 256> kSrgbToLinear = [] {
  std::array<float, 256> t{};
  for (int i = 0; i < 256; ++i) {
    const double c = i / 255.0;
    t[i] = float(c <= 0.04045 ? c / 12.92 : std::pow((c + 0.055) / 1.055, 2.4));
  }
  return t;
}();

unsigned char linear_to_srgb8(double l) {
  l = std::clamp(l, 0.0, 1.0);
  const double s = l <= 0.0031308 ? 12.92 * l : 1.055 * std::pow(l, 1.0 / 2.4) - 0.055;
  return static_cast<unsigned char>(std::lround(s * 255.0));
}
}  // namespace

void ImageTexture::StbiFree::operator()(unsigned char *p) const noexcept { stbi_image_free(p); }

ImageTexture::ImageTexture(const std::string &filename, bool linear) : linear_(linear) {
  int channels = 0;
  base_.reset(stbi_load(filename.c_str(), &width_, &height_, &channels, 3));
  if (!base_) {
    std::cerr << "Failed to load texture: " << filename << " (" << stbi_failure_reason() << ")\n";
    width_ = height_ = 0;
    return;
  }
  generate_mipmaps();
}

void ImageTexture::generate_mipmaps() {
  mips_.push_back({base_.get(), width_, height_});
  int w = width_, h = height_;
  const unsigned char *prev = base_.get();
  while (w > 1 && h > 1) {
    const int nw = w / 2, nh = h / 2;
    std::vector<unsigned char> next(size_t(nw) * nh * 3);
    for (int y = 0; y < nh; ++y)
      for (int x = 0; x < nw; ++x)
        for (int c = 0; c < 3; ++c) {
          const auto at = [&](int xx, int yy) { return prev[(size_t(yy) * w + xx) * 3 + c]; };
          if (linear_) {  // data textures (normal/bump): average the raw values
            next[(size_t(y) * nw + x) * 3 + c] = static_cast<unsigned char>(
                (at(2 * x, 2 * y) + at(2 * x + 1, 2 * y) + at(2 * x, 2 * y + 1) + at(2 * x + 1, 2 * y + 1) + 2) / 4);
          } else {// colour textures: average LIGHT, not gamma-encoded bytes (mips got darker)
            const double avg = 0.25 * (kSrgbToLinear[at(2 * x, 2 * y)] + kSrgbToLinear[at(2 * x + 1, 2 * y)] + kSrgbToLinear[at(2 * x, 2 * y + 1)] + kSrgbToLinear[at(2 * x + 1, 2 * y + 1)]);
            next[(size_t(y) * nw + x) * 3 + c] = linear_to_srgb8(avg);
          }
        }
    mip_storage_.push_back(std::move(next));
    mips_.push_back({mip_storage_.back().data(), nw, nh});
    prev = mip_storage_.back().data();
    w = nw;
    h = nh;
  }
}

Vec3 ImageTexture::value(double u, double v, const Vec3 &, double ray_t) const {
  if (!base_) return Vec3(1, 0, 1);  // magenta = "missing texture" (and it was logged at load)
  int level = 0;
  if (!linear_ && mips_.size() > 1) {  // still a distance heuristic: see the ray-cone note
    level = std::clamp(int(std::log2(std::max(ray_t * 0.2, 1.0))), 0, int(mips_.size()) - 1);
  }
  const MipLevel &m = mips_[level];
  u -= std::floor(u);
  v = 1.0 - (v - std::floor(v));
  const double fi = u * (m.width - 1), fj = v * (m.height - 1);
  const int i0 = int(fi), j0 = int(fj);
  const int i1 = std::min(i0 + 1, m.width - 1), j1 = std::min(j0 + 1, m.height - 1);
  const double tx = fi - i0, ty = fj - j0;
  const auto px = [&](int i, int j) {
    const unsigned char *p = m.data + (size_t(j) * m.width + i) * 3;
    return linear_ ? Vec3(p[0] / 255.0, p[1] / 255.0, p[2] / 255.0) : Vec3(kSrgbToLinear[p[0]], kSrgbToLinear[p[1]], kSrgbToLinear[p[2]]);
  };
  const Vec3 c0 = px(i0, j0) * (1 - tx) + px(i1, j0) * tx;
  const Vec3 c1 = px(i0, j1) * (1 - tx) + px(i1, j1) * tx;
  return c0 * (1 - ty) + c1 * ty;
}