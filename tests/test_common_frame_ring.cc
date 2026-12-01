// Unit tests of FrameRing.
//
// FrameRing is the core of the RX path: the libusb callback thread writes the unpacked Ethernet
// frames into it, and the BPF write thread takes them out and write()s. So both semantics and
// concurrency are tested here.
#include <atomic>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <span>
#include <thread>
#include <vector>

#include <doctest.h>

#include "tetherkitnext/common/cache.h"
#include "tetherkitnext/common/frame_ring.h"

using tetherkitnext::FrameRing;
using tetherkitnext::FrameView;
using tetherkitnext::kCacheLineSize;

namespace {

/// Builds a frame whose content is self-verifying: the first byte is the sequence number, and the
/// rest are derived from the sequence number.
std::vector<std::byte> MakeFrame(std::uint32_t length, std::uint8_t tag) {
  std::vector<std::byte> frame(length);
  for (std::uint32_t i = 0; i < length; ++i) {
    frame[i] = std::byte{static_cast<unsigned char>((tag + i) & 0xFFU)};
  }
  return frame;
}

bool VerifyFrame(std::span<const std::byte> frame, std::uint8_t tag) {
  for (std::size_t i = 0; i < frame.size(); ++i) {
    if (frame[i] != std::byte{static_cast<unsigned char>((tag + i) & 0xFFU)}) {
      return false;
    }
  }
  return true;
}

}  // namespace

TEST_SUITE("common.frame_ring") {

TEST_CASE("capacity is rounded up and the storage cost reported") {
  FrameRing ring(100, 1514);
  CHECK(ring.Capacity() == 128);
  CHECK(ring.MaxFrameBytes() == 1514);
  // Each slot = 128-byte header + 1514 bytes of data = 1642, rounded up to a multiple of 128 =
  // 1664.
  CHECK(ring.StorageBytes() == 128 * 1664);
}

TEST_CASE("reading an empty queue returns an empty view") {
  FrameRing ring(4, 1514);
  const FrameView view = ring.BeginRead();
  CHECK(view.Empty());
  CHECK(view.data == nullptr);
}

TEST_CASE("a single frame comes out as it went in") {
  FrameRing ring(4, 1514);
  const std::vector<std::byte> frame = MakeFrame(1514, 0x42);
  REQUIRE(ring.TryPush(frame));

  const FrameView view = ring.BeginRead();
  REQUIRE(view.length == 1514);
  CHECK(VerifyFrame(view.Bytes(), 0x42));
  ring.CommitRead();

  CHECK(ring.BeginRead().Empty());
}

TEST_CASE("an oversized frame is rejected without using a slot") {
  FrameRing ring(4, 128);
  const std::vector<std::byte> too_long = MakeFrame(129, 0x01);
  CHECK_FALSE(ring.TryPush(too_long));
  CHECK(ring.SizeSnapshot() == 0);
  // After one rejection the queue is still usable.
  CHECK(ring.TryPush(MakeFrame(128, 0x02)));
}

TEST_CASE("a full queue rejects pushes") {
  FrameRing ring(4, 64);
  for (std::uint8_t i = 0; i < 4; ++i) {
    REQUIRE(ring.TryPush(MakeFrame(64, i)));
  }
  CHECK(ring.SizeSnapshot() == 4);
  CHECK_FALSE(ring.TryPush(MakeFrame(64, 9)));
}

TEST_CASE("BeginWrite/CommitWrite zero-copy path") {
  FrameRing ring(4, 1514);
  const std::span<std::byte> dst = ring.BeginWrite();
  REQUIRE(dst.size() == 1514);
  // Construct in place directly on the reserved slot, simulating a memcpy in from a USB buffer.
  for (std::size_t i = 0; i < 100; ++i) {
    dst[i] = std::byte{static_cast<unsigned char>((0x77 + i) & 0xFFU)};
  }
  ring.CommitWrite(100);

  const FrameView view = ring.BeginRead();
  REQUIRE(view.length == 100);
  CHECK(VerifyFrame(view.Bytes(), 0x77));
  ring.CommitRead();
}

TEST_CASE("mixed frame sizes wrapping repeatedly never mix up data") {
  FrameRing ring(4, 2048);
  // Capacity 4, run 500 rounds with a different length each round, forcing the indices to wrap
  // around and reuse slots.
  for (std::uint32_t round = 0; round < 500; ++round) {
    const auto length = static_cast<std::uint32_t>(14 + (round * 37) % 2000);
    const auto tag = static_cast<std::uint8_t>(round & 0xFFU);
    REQUIRE(ring.TryPush(MakeFrame(length, tag)));

    const FrameView view = ring.BeginRead();
    REQUIRE(view.length == length);
    CHECK(VerifyFrame(view.Bytes(), tag));
    ring.CommitRead();
  }
}

TEST_CASE("every frame's data starts on a cache-line boundary") {
  // Performance invariant: frame data must land on cache line boundaries so that memcpy and write()
  // take the optimal path.
  FrameRing ring(8, 1514);
  for (int i = 0; i < 8; ++i) {
    const std::span<std::byte> dst = ring.BeginWrite();
    REQUIRE_FALSE(dst.empty());
    CHECK(reinterpret_cast<std::uintptr_t>(dst.data()) % kCacheLineSize == 0);
    ring.CommitWrite(64);
  }
}

TEST_CASE("parked consumer is woken by a producer publish") {
  FrameRing ring(8, 64);
  std::atomic<bool> woke{false};
  std::thread consumer([&] {
    while (ring.ReadableApprox() == 0) {
      ring.WaitForReadable([] { return false; });
    }
    woke.store(true);
  });
  std::this_thread::sleep_for(std::chrono::milliseconds(20));
  CHECK_FALSE(woke.load());  // really parked, not spinning past the empty ring
  const auto frame = MakeFrame(32, 7);
  REQUIRE(ring.TryPush(frame));
  consumer.join();
  CHECK(woke.load());
}

TEST_CASE("Wake() releases a parked consumer so it can observe an abort flag") {
  FrameRing ring(8, 64);
  std::atomic<bool> abort{false};
  std::thread consumer([&] {
    while (!abort.load()) {
      ring.WaitForReadable([&] { return abort.load(); });
    }
  });
  std::this_thread::sleep_for(std::chrono::milliseconds(20));
  abort.store(true);
  ring.Wake();
  consumer.join();  // hangs forever if the wakeup is lost
  CHECK(ring.ReadableApprox() == 0);
}

TEST_CASE("park/wake handshake loses no wakeups under a bursty producer") {
  FrameRing ring(16, 64);
  constexpr std::uint32_t kFrames = 200'000;
  std::uint32_t received = 0;
  std::thread consumer([&] {
    while (received < kFrames) {
      auto batch = ring.BeginBatchRead();
      if (batch.Next().Empty()) {
        ring.WaitForReadable([] { return false; });
        continue;
      }
      ++received;
      while (!batch.Next().Empty()) {
        ++received;
      }
    }
  });
  const auto frame = MakeFrame(16, 1);
  for (std::uint32_t sent = 0; sent < kFrames;) {
    if (ring.TryPush(frame)) {
      ++sent;
      if (sent % 4096 == 0) {
        // Let the consumer drain and park, so the wake path is exercised.
        std::this_thread::sleep_for(std::chrono::microseconds(100));
      }
    } else {
      std::this_thread::yield();
    }
  }
  consumer.join();
  CHECK(received == kFrames);
}

TEST_CASE("200,000 frames across threads: none lost, none reordered") {
  constexpr std::uint32_t kTotal = 200'000;
  FrameRing ring(512, 512);

  std::atomic<bool> corrupted{false};

  std::thread producer([&] {
    std::uint32_t sent = 0;
    while (sent < kTotal) {
      const std::span<std::byte> dst = ring.BeginWrite();
      if (dst.empty()) {
        std::this_thread::yield();
        continue;
      }
      // Both length and content are determined by the sequence number, so the consumer can verify
      // independently.
      const auto length = static_cast<std::uint32_t>(14 + (sent % 400));
      const auto tag = static_cast<std::uint8_t>(sent & 0xFFU);
      for (std::uint32_t i = 0; i < length; ++i) {
        dst[i] = std::byte{static_cast<unsigned char>((tag + i) & 0xFFU)};
      }
      ring.CommitWrite(length);
      ++sent;
    }
  });

  std::uint32_t received = 0;
  while (received < kTotal) {
    const FrameView view = ring.BeginRead();
    if (view.Empty()) {
      std::this_thread::yield();
      continue;
    }
    const auto expected_length = static_cast<std::uint32_t>(14 + (received % 400));
    const auto expected_tag = static_cast<std::uint8_t>(received & 0xFFU);
    if (view.length != expected_length || !VerifyFrame(view.Bytes(), expected_tag)) {
      corrupted.store(true, std::memory_order_relaxed);
      ring.CommitRead();
      break;
    }
    ring.CommitRead();
    ++received;
  }

  producer.join();
  CHECK_FALSE(corrupted.load());
  CHECK(received == kTotal);
  CHECK(ring.TotalEnqueued() == kTotal);
  CHECK(ring.TotalDequeued() == kTotal);
}

}  // TEST_SUITE("common.frame_ring")

TEST_SUITE("common.frame_ring_batch") {

TEST_CASE("batch write: invisible while staged, visible all at once after publishing") {
  FrameRing ring(16, 1514);
  {
    auto batch = ring.BeginBatchWrite();
    for (std::uint8_t i = 0; i < 5; ++i) {
      REQUIRE(batch.Push(MakeFrame(64, i)));
    }
    CHECK(batch.Staged() == 5);
    CHECK(batch.Published() == 0);
    // Key semantics: not yet published, so the consumer sees not a single frame.
    CHECK(ring.SizeSnapshot() == 0);
    CHECK(ring.BeginRead().Empty());
  }  // destructor -> one PublishWrite(5)
  CHECK(ring.SizeSnapshot() == 5);
}

TEST_CASE("batch write: staging continues after an explicit Publish") {
  FrameRing ring(16, 1514);
  auto batch = ring.BeginBatchWrite();
  REQUIRE(batch.Push(MakeFrame(64, 1)));
  REQUIRE(batch.Push(MakeFrame(64, 2)));
  batch.Publish();
  CHECK(batch.Published() == 2);
  CHECK(batch.Staged() == 0);
  CHECK(ring.SizeSnapshot() == 2);

  REQUIRE(batch.Push(MakeFrame(64, 3)));
  CHECK(batch.Staged() == 1);
  batch.Publish();
  CHECK(batch.Published() == 3);
  CHECK(ring.SizeSnapshot() == 3);
}

TEST_CASE("batch write: Begin returns empty when full, and staged frames are still published") {
  FrameRing ring(4, 64);
  {
    auto batch = ring.BeginBatchWrite();
    std::uint32_t accepted = 0;
    for (std::uint8_t i = 0; i < 10; ++i) {
      if (!batch.Push(MakeFrame(64, i))) {
        break;
      }
      ++accepted;
    }
    CHECK(accepted == 4);  // capacity 4, fully utilized
    CHECK(batch.Staged() == 4);
  }
  CHECK(ring.SizeSnapshot() == 4);
}

TEST_CASE("batch read: views stay valid until release, slots are reused only after it") {
  FrameRing ring(8, 1514);
  for (std::uint8_t i = 0; i < 4; ++i) {
    REQUIRE(ring.TryPush(MakeFrame(100, static_cast<std::uint8_t>(0x20 + i))));
  }

  std::vector<FrameView> views;
  {
    auto batch = ring.BeginBatchRead();
    for (int i = 0; i < 4; ++i) {
      const FrameView view = batch.Next();
      REQUIRE_FALSE(view.Empty());
      views.push_back(view);
    }
    CHECK(batch.Next().Empty());  // all taken
    CHECK(batch.Staged() == 4);
    // Key semantics: not yet released, so all views still point to valid content that has not been
    // overwritten. This is exactly the precondition for "gather a batch and write it out
    // zero-copy".
    for (std::size_t i = 0; i < views.size(); ++i) {
      CHECK(views[i].length == 100);
      CHECK(VerifyFrame(views[i].Bytes(), static_cast<std::uint8_t>(0x20 + i)));
    }
    // Before release, the free slots the producer sees should not include these 4.
    CHECK(ring.SizeSnapshot() == 4);
  }  // destructor -> one PublishRead(4)
  CHECK(ring.SizeSnapshot() == 0);
}

TEST_CASE("batch read: reading continues after an explicit Release") {
  FrameRing ring(8, 1514);
  for (std::uint8_t i = 0; i < 6; ++i) {
    REQUIRE(ring.TryPush(MakeFrame(64, i)));
  }
  auto batch = ring.BeginBatchRead();
  for (int i = 0; i < 3; ++i) {
    REQUIRE_FALSE(batch.Next().Empty());
  }
  batch.Release();
  CHECK(batch.Released() == 3);
  CHECK(ring.SizeSnapshot() == 3);
  for (int i = 0; i < 3; ++i) {
    REQUIRE_FALSE(batch.Next().Empty());
  }
  batch.Release();
  CHECK(batch.Released() == 6);
  CHECK(ring.SizeSnapshot() == 0);
}

TEST_CASE("mixing batch and per-frame APIs keeps FIFO order and content") {
  FrameRing ring(16, 1514);
  // First push 2 per frame, then push 3 in a batch, then read 5 in a batch.
  REQUIRE(ring.TryPush(MakeFrame(64, 0)));
  REQUIRE(ring.TryPush(MakeFrame(64, 1)));
  {
    auto batch = ring.BeginBatchWrite();
    for (std::uint8_t i = 2; i < 5; ++i) {
      REQUIRE(batch.Push(MakeFrame(64, i)));
    }
  }
  auto batch = ring.BeginBatchRead();
  for (std::uint8_t i = 0; i < 5; ++i) {
    const FrameView view = batch.Next();
    REQUIRE_FALSE(view.Empty());
    CHECK(VerifyFrame(view.Bytes(), i));
  }
  CHECK(batch.Next().Empty());
}

TEST_CASE("batch API, 200,000 frames across threads: none lost, none reordered") {
  constexpr std::uint32_t kTotal = 200'000;
  constexpr std::uint32_t kBatch = 32;
  FrameRing ring(1024, 512);
  std::atomic<bool> corrupted{false};

  std::thread producer([&] {
    std::uint32_t sent = 0;
    while (sent < kTotal) {
      auto batch = ring.BeginBatchWrite();
      for (std::uint32_t i = 0; i < kBatch && sent < kTotal; ++i) {
        const std::span<std::byte> dst = batch.Begin();
        if (dst.empty()) {
          break;
        }
        const auto length = static_cast<std::uint32_t>(14 + (sent % 400));
        const auto tag = static_cast<std::uint8_t>(sent & 0xFFU);
        for (std::uint32_t k = 0; k < length; ++k) {
          dst[k] = std::byte{static_cast<unsigned char>((tag + k) & 0xFFU)};
        }
        batch.Commit(length);
        ++sent;
      }
    }
  });

  std::uint32_t received = 0;
  while (received < kTotal) {
    auto batch = ring.BeginBatchRead();
    for (std::uint32_t i = 0; i < kBatch && received < kTotal; ++i) {
      const FrameView view = batch.Next();
      if (view.Empty()) {
        break;
      }
      const auto expected_length = static_cast<std::uint32_t>(14 + (received % 400));
      const auto expected_tag = static_cast<std::uint8_t>(received & 0xFFU);
      if (view.length != expected_length || !VerifyFrame(view.Bytes(), expected_tag)) {
        corrupted.store(true, std::memory_order_relaxed);
        received = kTotal;
        break;
      }
      ++received;
    }
  }

  producer.join();
  CHECK_FALSE(corrupted.load());
  CHECK(ring.TotalDequeued() == ring.TotalEnqueued());
}

}  // TEST_SUITE("common.frame_ring_batch")
