//
//  Data+Hash.swift
//  Tiercel
//
//  Created by Daniels on 2019/1/22.
//  Copyright © 2019 Daniels. All rights reserved.
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in
//  all copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
//  THE SOFTWARE.
//

import Foundation
import CommonCrypto

extension Data: TiercelCompatible { }
extension TiercelWrapper where Base == Data {
    public var md5: String {
        return digest(.md5)
    }
    
    public var sha1: String {
        return digest(.sha1)
    }
    
    public var sha256: String {
        return digest(.sha256)
    }
    
    public var sha512: String {
        return digest(.sha512)
    }
    
    private func digest(_ type: FileChecksumHelper.VerificationType) -> String {
        var hasher = IncrementalHasher(type: type)
        base.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            hasher.update(bytes)
        }
        return hasher.finalize()
    }
}


/// 增量摘要计算器
///
/// CommonCrypto 的单次调用只接受 32 位的 CC_LONG 长度，直接把整个 Data 的 count 转成 CC_LONG
/// 会在 4 GiB 及以上时触发溢出陷阱。这里统一使用 *_Init / *_Update / *_Final，
/// 每次 Update 只喂入有上限的数据块，总长度始终以 64 位 Int 计数。
struct IncrementalHasher {
    
    /// 单次 Update 的最大字节数，远小于 CC_LONG.max，且在 32 位 Int 上也不会溢出
    static let maxUpdateLength = 1 << 30
    
    private let type: FileChecksumHelper.VerificationType
    
    private var md5Context = CC_MD5_CTX()
    
    private var sha1Context = CC_SHA1_CTX()
    
    private var sha256Context = CC_SHA256_CTX()
    
    private var sha512Context = CC_SHA512_CTX()
    
    init(type: FileChecksumHelper.VerificationType) {
        self.type = type
        switch type {
        case .md5:
            _ = CC_MD5_Init(&md5Context)
        case .sha1:
            _ = CC_SHA1_Init(&sha1Context)
        case .sha256:
            _ = CC_SHA256_Init(&sha256Context)
        case .sha512:
            _ = CC_SHA512_Init(&sha512Context)
        }
    }
    
    mutating func update(_ bytes: UnsafeRawBufferPointer) {
        guard var address = bytes.baseAddress else { return }
        var remaining = bytes.count
        while remaining > 0 {
            let length = Swift.min(remaining, IncrementalHasher.maxUpdateLength)
            let chunkLength = CC_LONG(length)
            switch type {
            case .md5:
                _ = CC_MD5_Update(&md5Context, address, chunkLength)
            case .sha1:
                _ = CC_SHA1_Update(&sha1Context, address, chunkLength)
            case .sha256:
                _ = CC_SHA256_Update(&sha256Context, address, chunkLength)
            case .sha512:
                _ = CC_SHA512_Update(&sha512Context, address, chunkLength)
            }
            address += length
            remaining -= length
        }
    }
    
    mutating func finalize() -> String {
        var digest: [UInt8]
        switch type {
        case .md5:
            digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
            _ = CC_MD5_Final(&digest, &md5Context)
        case .sha1:
            digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
            _ = CC_SHA1_Final(&digest, &sha1Context)
        case .sha256:
            digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
            _ = CC_SHA256_Final(&digest, &sha256Context)
        case .sha512:
            digest = [UInt8](repeating: 0, count: Int(CC_SHA512_DIGEST_LENGTH))
            _ = CC_SHA512_Final(&digest, &sha512Context)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
