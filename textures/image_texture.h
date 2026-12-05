#pragma once 
#include "texture.h"
#include <memory>
#include <string>
#include <vector>
class ImageTexture : public Texture {
public:
  explicit ImageTexture(const std::string &filename, bool linear = false);
  Vec3 value(double u, double v, const Vec3 &point, double ray_t = 0.0) const override;

  const unsigned char *data() const { return base_.get(); }  // level 0, tightly packed RGB8
  int width() const { return width_; }
  int height() const { return height_; }
  bool is_linear() const { return linear_; }

private:
  struct StbiFree { void operator()(unsigned char *p) const noexcept; };
  struct MipLevel { const unsigned char *data; int width, height; };

  void generate_mipmaps();

  std::unique_ptr<unsigned char[], StbiFree> base_;
  std::vector<std::vector<unsigned char>> mip_storage_;  // levels 1..N (level 0 is base_)
  std::vector<MipLevel> mips_;                           // non-owning views, level 0 first
  int width_ = 0, height_ = 0;
  bool linear_ = false;
};
