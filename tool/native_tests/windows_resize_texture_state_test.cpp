// Verifies the production frame-state helper with real ANGLE/D3D11 output.
#include "angle_surface_manager.h"
#include "media_kit_video_frame_state.h"

#include <chrono>
#include <cstdint>
#include <iostream>
#include <stdexcept>
#include <thread>
#include <utility>
#include <vector>

namespace {
struct Frame {
  int64_t width;
  int64_t height;
  HANDLE handle;
  Microsoft::WRL::ComPtr<ID3D11Texture2D> texture;
};

void Require(bool value, const char* message) {
  if (!value) throw std::runtime_error(message);
}

bool ReadReady(ANGLESurfaceManager& surface) {
  const auto deadline =
      std::chrono::steady_clock::now() + std::chrono::seconds(2);
  while (std::chrono::steady_clock::now() < deadline) {
    if (surface.Read()) return true;
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
  return false;
}

void Draw(ANGLESurfaceManager& surface, float red, float green, float blue) {
  surface.Draw([=] {
    glClearColor(red, green, blue, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    return true;
  });
}

void CheckDeliveredPixels(const std::shared_ptr<const Frame>& frame,
                          uint8_t red, uint8_t green, uint8_t blue) {
  Require(frame && frame->texture, "no completed frame resource");
  D3D11_TEXTURE2D_DESC descriptor{};
  frame->texture->GetDesc(&descriptor);
  descriptor.Usage = D3D11_USAGE_STAGING;
  descriptor.BindFlags = 0;
  descriptor.MiscFlags = 0;
  descriptor.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
  Microsoft::WRL::ComPtr<ID3D11Device> device;
  frame->texture->GetDevice(&device);
  Microsoft::WRL::ComPtr<ID3D11DeviceContext> context;
  device->GetImmediateContext(&context);
  Microsoft::WRL::ComPtr<ID3D11Texture2D> staging;
  Require(SUCCEEDED(device->CreateTexture2D(&descriptor, nullptr, &staging)),
          "cannot allocate test readback texture");
  context->CopyResource(staging.Get(), frame->texture.Get());
  D3D11_MAPPED_SUBRESOURCE mapped{};
  Require(SUCCEEDED(
              context->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &mapped)),
          "cannot read completed test frame");
  const auto* pixel = static_cast<const uint8_t*>(mapped.pData);
  const bool matches = pixel[0] == blue && pixel[1] == green &&
                       pixel[2] == red && pixel[3] == 255;
  context->Unmap(staging.Get(), 0);
  Require(matches, "published frame pixels do not match the completed render");
}
}  // namespace

int main() {
  try {
    StableTextureFrameState<Frame> retry_state;
    Require(retry_state.EnsureRegistered([] { return int64_t{-1}; }) == 0 &&
                retry_state.texture_id() == 0,
            "failed texture registration was treated as a valid ID");
    Require(retry_state.EnsureRegistered([] { return int64_t{78}; }) == 78,
            "texture registration did not recover after a failed attempt");

    StableTextureFrameState<Frame> state;
    int registrations = 0;
    const auto id = state.EnsureRegistered([&] {
      ++registrations;
      return int64_t{77};
    });
    Require(id == 77, "initial texture ID was not registered");

    ANGLESurfaceManager surface(320, 180);
    Draw(surface, 0, 1, 0);
    Require(ReadReady(surface), "initial ANGLE frame did not complete");
    const auto initial = std::make_shared<Frame>(
        Frame{320, 180, surface.handle(),
              surface.TextureForHandle(surface.handle())});
    state.Publish(initial);
    CheckDeliveredPixels(state.Acquire(), 0, 255, 0);
    surface.Draw([] { return false; });
    Require(!surface.Read(), "failed ANGLE render was marked as a new frame");
    Require(state.Acquire() == initial,
            "failed ANGLE render replaced the last completed frame");

    for (const auto& size :
         {std::pair<int, int>{640, 360}, {256, 144}, {960, 540}, {320, 180}}) {
      const auto previous = state.Acquire();
      Require(previous && previous->texture,
              "previous completed frame was lost before resize");
      const auto previous_handle = previous->handle;

      surface.SetSize(size.first, size.second);
      Require(previous->handle == previous_handle && previous->texture,
              "resize released the previous completed surface lease");
      Require(state.EnsureRegistered([&] {
                ++registrations;
                return int64_t{99};
              }) == id &&
                  registrations == 1,
              "resize changed or re-registered the Flutter texture ID");
      Require(state.Acquire() == previous,
              "resize replaced the visible frame before completion");

      Draw(surface, 0, 0, 1);
      Require(ReadReady(surface), "resized ANGLE frame did not complete");
      auto next = std::make_shared<Frame>(
          Frame{size.first, size.second, surface.handle(),
                surface.TextureForHandle(surface.handle())});
      state.Publish(next);
      Require(state.Acquire()->width == size.first &&
                  state.Acquire()->height == size.second,
              "completed resized frame dimensions were not published");
      CheckDeliveredPixels(state.Acquire(), 0, 0, 255);

    }

    std::cout << "PASS: stable texture ID, retained completed frame, "
                 "completed resize publication and pixel contents\n";
    return 0;
  } catch (const std::exception& error) {
    std::cerr << "FAIL: " << error.what() << '\n';
    return 1;
  }
}
