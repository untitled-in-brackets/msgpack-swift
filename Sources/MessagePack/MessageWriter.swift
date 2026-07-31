// MIT License
//
// Copyright © 2023–2024 Darren Mo.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// Provides an interface to incrementally construct a message.
public struct MessageWriter: ~Copyable {
   static let initialCapacity = 4096

   // Manually manage an unsafe mutable buffer pointer instead of using `Data`.
   // `Data` is slow to append single bytes because it always calls `memmove`
   // rather than just storing the byte.
   private var buffer: UnsafeMutableBufferPointer<UInt8>! = .allocate(capacity: initialCapacity)
   private var totalByteCount = 0

   deinit {
      buffer?.deallocate()
   }

   // MARK: - Writing Bytes

   /// Appends a single byte to the message.
   ///
   /// - SeeAlso: ``write(_:)``
   public mutating func write(byte: UInt8) {
      let writeIndex = totalByteCount
      ensureCapacity(totalByteCount + 1)
      totalByteCount += 1
      buffer.initializeElement(at: writeIndex, to: byte)
   }

   /// Appends a buffer of bytes to the message.
   ///
   /// - Postcondition: The passed-in buffer is still allocated after the method returns. The caller is
   ///    responsible for managing its memory.
   ///
   /// - SeeAlso: ``write(byte:)``
   public mutating func write(_ bytes: UnsafeRawBufferPointer) {
      let writeStartIndex = totalByteCount
      ensureCapacity(totalByteCount + bytes.count)
      totalByteCount += bytes.count

      bytes.withMemoryRebound(to: UInt8.self) { bytes in
         let writeEndIndex = buffer[writeStartIndex..<totalByteCount].initialize(fromContentsOf: bytes)
         precondition(writeEndIndex == totalByteCount)
      }
   }

   mutating func expectingWrites(byteCount: Int, writeBytes: (inout Self) -> Void) {
      let byteCountBeforeWrites = totalByteCount

      writeBytes(&self)

      let writtenByteCount = totalByteCount - byteCountBeforeWrites
      precondition(writtenByteCount == byteCount, "Expected \(byteCount) byte(s) to be written but found \(writtenByteCount).")
   }

   private static func roundUpToPageSize(_ size: Int, pageSize: Int = 4096) -> Int {
      return (size + pageSize - 1) / pageSize * pageSize
   }

   /// Grows the buffer so `needed` bytes of *logical* size can be stored.
   ///
   /// Must be called **before** bumping ``totalByteCount`` for a pending write. Only the
   /// already-written prefix (`totalByteCount`) is initialized in `buffer`; copying a larger
   /// count (as the post-`realloc` rewrite briefly did) extends past the old allocation and can
   /// trap with `UnsafeMutablePointer.initialize overlapping range` when the new allocation sits
   /// near the old one in address space (common on Linux allocators).
   private mutating func ensureCapacity(_ needed: Int) {
      var capacity = buffer.count
      guard needed > capacity else {
         return
      }

      capacity = max(capacity * 2, needed)
      capacity = Self.roundUpToPageSize(capacity)
      precondition(needed <= capacity)

      let initializedCount = totalByteCount
      let newBuffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: capacity)
      if initializedCount > 0, let oldBase = buffer.baseAddress, let newBase = newBuffer.baseAddress {
         newBase.initialize(from: oldBase, count: initializedCount)
      }
      buffer.deallocate()
      buffer = newBuffer
   }

   // MARK: - Getting the Message

   consuming func finish() -> Data {
      guard let baseAddress = buffer.baseAddress else {
         return Data()
      }

      // Set to `nil` so that `deinit` does not prematurely deallocate the buffer.
      // The buffer’s lifetime will be managed by the `Data` instance.
      buffer = nil

      return Data(bytesNoCopy: baseAddress,
                  count: totalByteCount,
                  deallocator: .custom({ (baseAddress, _) in baseAddress.deallocate() }))
   }
}
