#ifndef PILIPLUS_MEDIA_KIT_VIDEO_FRAME_STATE_H_
#define PILIPLUS_MEDIA_KIT_VIDEO_FRAME_STATE_H_

#include <cstdint>
#include <memory>
#include <mutex>
#include <utility>

// Keeps Flutter's registered texture identity stable while publishing only
// complete frames. A resize can prepare another frame without invalidating
// the currently visible one.
template <class Frame>
class StableTextureFrameState {
 public:
  template <class Register>
  int64_t EnsureRegistered(Register&& register_texture) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (texture_id_ == 0) {
      const auto registered = std::forward<Register>(register_texture)();
      if (registered > 0) texture_id_ = registered;
    }
    return texture_id_;
  }

  int64_t texture_id() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return texture_id_;
  }

  void Publish(std::shared_ptr<const Frame> frame) {
    if (!frame) return;
    std::lock_guard<std::mutex> lock(mutex_);
    visible_frame_ = std::move(frame);
  }

  std::shared_ptr<const Frame> Acquire() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return visible_frame_;
  }

  void Clear() {
    std::lock_guard<std::mutex> lock(mutex_);
    visible_frame_.reset();
    texture_id_ = 0;
  }

 private:
  mutable std::mutex mutex_;
  int64_t texture_id_ = 0;
  std::shared_ptr<const Frame> visible_frame_;
};

#endif  // PILIPLUS_MEDIA_KIT_VIDEO_FRAME_STATE_H_
