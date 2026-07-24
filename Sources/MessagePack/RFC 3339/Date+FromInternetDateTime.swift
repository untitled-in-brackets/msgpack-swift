// MIT License
//
// Copyright © 2023 Darren Mo.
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

extension Date {
   init?(internetDateTime string: String) {
      var hasFractionalSeconds = false
      self.init(internetDateTime: string, hasFractionalSeconds: &hasFractionalSeconds)
   }

   init?(internetDateTime string: String, hasFractionalSeconds: inout Bool) {
      // Stdlib-only RFC 3339 parser.
      //
      // Previously used `Date(_:strategy: .iso8601…)` from FoundationEssentials, but
      // the `.timeZone(separator:)` / `TimeZone` path pulls in
      // `FoundationInternationalization` / `_FoundationICU` on WASM builds. Parsing
      // manually and constructing via `Date(timeIntervalSince1970:)` (which IS in
      // FoundationEssentials) keeps us ICU-free.
      //
      // Accepted grammar: YYYY-MM-DDTHH:MM:SS[.fff...] (Z | ±HH:MM | ±HHMM)
      // RFC 3339 §5.6 allows either 'T' or a space separator; we accept both.
      guard let parsed = _RFC3339Parser.parse(string, hasFractionalSeconds: &hasFractionalSeconds) else {
         return nil
      }
      self = Date(timeIntervalSince1970: parsed)
   }
}

/// Internal stdlib-only RFC 3339 parser used by `Date.init(internetDateTime:)`.
enum _RFC3339Parser {
   /// Returns the Unix timestamp (seconds since 1970-01-01T00:00:00Z) for a valid
   /// RFC 3339 `date-time`, or nil on any parse failure.
   static func parse(_ string: String, hasFractionalSeconds: inout Bool) -> TimeInterval? {
      let scalars = Array(string.unicodeScalars)
      var i = 0
      let n = scalars.count

      guard let year = readDigits(scalars, at: &i, upTo: n, count: 4),
            read(scalars, at: &i, upTo: n, expected: "-"),
            let month = readDigits(scalars, at: &i, upTo: n, count: 2),
            read(scalars, at: &i, upTo: n, expected: "-"),
            let day = readDigits(scalars, at: &i, upTo: n, count: 2),
            readTimeSeparator(scalars, at: &i, upTo: n),
            let hour = readDigits(scalars, at: &i, upTo: n, count: 2),
            read(scalars, at: &i, upTo: n, expected: ":"),
            let minute = readDigits(scalars, at: &i, upTo: n, count: 2),
            read(scalars, at: &i, upTo: n, expected: ":"),
            let second = readDigits(scalars, at: &i, upTo: n, count: 2) else {
         return nil
      }

      // Optional fractional seconds.
      var fractional: Double = 0
      hasFractionalSeconds = false
      if i < n, scalars[i] == "." {
         i += 1
         var digits = 0
         var value: Double = 0
         var place: Double = 0.1
         while i < n, let d = decimalDigitValue(scalars[i]) {
            value += Double(d) * place
            place /= 10
            digits += 1
            i += 1
         }
         guard digits > 0 else { return nil }
         hasFractionalSeconds = true
         fractional = value
      }

      // Time zone: 'Z' | '±HH:MM' | '±HHMM' | '±HH'
      guard i < n else { return nil }
      let tzOffsetSeconds: Int
      let tzChar = scalars[i]
      if tzChar == "Z" || tzChar == "z" {
         i += 1
         tzOffsetSeconds = 0
      } else if tzChar == "+" || tzChar == "-" {
         let sign = tzChar == "-" ? -1 : 1
         i += 1
         guard let tzHour = readDigits(scalars, at: &i, upTo: n, count: 2) else {
            return nil
         }
         var tzMinute = 0
         if i < n {
            if scalars[i] == ":" {
               i += 1
               guard let m = readDigits(scalars, at: &i, upTo: n, count: 2) else {
                  return nil
               }
               tzMinute = m
            } else if let m = readDigits(scalars, at: &i, upTo: n, count: 2) {
               tzMinute = m
            }
         }
         tzOffsetSeconds = sign * (tzHour * 3600 + tzMinute * 60)
      } else {
         return nil
      }

      // Trailing garbage? Reject.
      guard i == n else { return nil }

      // Validate ranges (lenient on days-per-month — `daysFromCivil` folds overflow
      // into the next month, which matches Foundation's ISO8601 behavior loosely
      // enough for our purposes).
      guard (1...12).contains(month),
            (1...31).contains(day),
            (0...23).contains(hour),
            (0...59).contains(minute),
            (0...60).contains(second) else {  // 60 permitted for leap second
         return nil
      }

      let days = daysFromCivil(year: year, month: month, day: day)
      let seconds = Int64(days) * 86_400
         + Int64(hour) * 3600
         + Int64(minute) * 60
         + Int64(second)
         - Int64(tzOffsetSeconds)

      return Double(seconds) + fractional
   }

   // MARK: – Primitive helpers

   /// Howard Hinnant's algorithm — days from 1970-01-01 to the given civil date.
   /// Handles proleptic Gregorian, including negative years.
   /// See https://howardhinnant.github.io/date_algorithms.html
   private static func daysFromCivil(year y: Int, month m: Int, day d: Int) -> Int {
      let yAdj = y - (m <= 2 ? 1 : 0)
      let era = (yAdj >= 0 ? yAdj : yAdj - 399) / 400
      let yoe = yAdj - era * 400                                  // [0, 399]
      let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1    // [0, 365]
      let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy             // [0, 146096]
      return era * 146_097 + doe - 719_468
   }

   @inline(__always)
   private static func decimalDigitValue(_ s: Unicode.Scalar) -> Int? {
      guard s.value >= 0x30, s.value <= 0x39 else { return nil }
      return Int(s.value - 0x30)
   }

   private static func readDigits(_ scalars: [Unicode.Scalar], at i: inout Int, upTo n: Int, count: Int) -> Int? {
      guard i + count <= n else { return nil }
      var value = 0
      for k in 0..<count {
         guard let d = decimalDigitValue(scalars[i + k]) else { return nil }
         value = value * 10 + d
      }
      i += count
      return value
   }

   private static func read(_ scalars: [Unicode.Scalar], at i: inout Int, upTo n: Int, expected: Unicode.Scalar) -> Bool {
      guard i < n, scalars[i] == expected else { return false }
      i += 1
      return true
   }

   private static func readTimeSeparator(_ scalars: [Unicode.Scalar], at i: inout Int, upTo n: Int) -> Bool {
      guard i < n else { return false }
      let c = scalars[i]
      if c == "T" || c == "t" || c == " " {
         i += 1
         return true
      }
      return false
   }
}
