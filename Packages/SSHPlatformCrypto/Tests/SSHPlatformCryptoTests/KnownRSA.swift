// Copyright 2026 MAGRATHEAN UK LTD.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Known answers for one throwaway key of 2048 bits, made for this file with plain integer arithmetic in Python and used
/// nowhere. Its first prime is the smaller one, which ssh-keygen never writes but Go's key generator does. These need no
/// other library and no ssh-keygen, so they run on every platform.
enum KnownRSA {
    static let message = Data("sign-in".utf8)
    static let exponent = Data([1, 0, 1])

    static let modulus = bytes(
            "bd70c565d704295f8a094ed008e3c5042ea2c4d9857ae0fd7375cd08bed48bd6631faec2df3f2b0bdba01f9a49fda42d"
                + "8c030b372d246a839e606f1ebe01258abd3dab1916ec190fb031ab8ed3db7a035c1c13c2367e34ecb9ac8f2c956ead86"
                + "1ac05f0462b93c1f4917f3d86e3ff2b26310fdb7c362cb087e713f0d9a5e8aab264e951c5df110678b98b2eb5e382432"
                + "b2a4aff1ca9da35bbcd0490fa75ab19885eb47e1aea2b2270105d27287b81b613d96313bac3c750a8b8fd9a40c848007"
                + "90bd7fc6f0f7ed8ad318b264fa5fcf973eb697be204349e2556b3bec90498b9a60992c7b90a133702b68094373c4829a"
                + "51e7b5297e2e1c2597bd167f6f64d6b5")
    static let privateExponent = bytes(
            "92d2591b61f706bdd634fa913fa2902a7a9e8a6470105959f5e781fe5a304f24dc744cb519e35250816a6bb3dfcea634"
                + "eac3dd28696344ee378c53f3069dcae3e961673f2dc5d472954319ccbba3e9bfbadec3ed8ce069d262e13ba1f93aeb5f"
                + "f951c91294152e64acf8d473949719596a705bc3d5b9b6d4217351c410355fd08aa387e29c1ca633a049cc8485a0128d"
                + "39b7e74bf6128836dd3439f8cc876d07521675b071b0275bf9f5c4f5198fb89917525bd279c91f5489227949c2b8c319"
                + "9e172c79dccad02f37d32ed0c174fba31d1cce644fdfbe5062beefbc4f41c01f6ece587c3276cf9f9d22557fdd6ec48b"
                + "78b1ffd75834cd9939b0d2ad0afb00ad")
    static let prime1 = bytes(
            "da3295dcc438340df8631846ba1d4d02ad63b577e3f07659a7451cbb2a7f0ae1b358576d83952eec72ed1767063233ee"
                + "4cb3c7eb18bad8c6dd8ef9ed225076109281c177d7e8b2906e6a1db5449e7c62a859fd97cd8714d1ad6be33d4535171f"
                + "2ae5d14b489a5a4a7c9d37a20893cb896922b56ec6a4592dd181ed43ab9975e7")
    static let prime2 = bytes(
            "de42c339c1073cb98151ef6cec226b814e29a9bae02ffaaa7da2b978cc82934a803b02ed151c412afea9a5e5c21f5a64"
                + "c613aead4cdc9a6804273770d14d7f47cdf5ef8667fd10ec73d1fe7e25055d8c11aad4dc5e7545c0876c00b441fe0b82"
                + "cceb356f8f4352d28200605e8469a1f64be7bcc681630e0cb06c28a265bb4303")
    static let coefficient = bytes(
            "c557c46df31da119f81fcb448b8cd710c6ec0f65e1496fe319847c00c71cd38f4553c7e6d57d9989dcc57d70104e789f"
                + "fe96817526fa43daf608fded650229301e5a2a4348d79f3ab67c322cfe71378de96fbd6100f3b7aa249b4317344bf34e"
                + "6a75e91e52ad8fcfd68538cb641798fa2088b4dd56a29d9c2d1547c898b5cfd9")
    static let signatureSHA1 = bytes(
            "ad3dc7cdb8f53ce36f2d1eee01c5153e034a4ed6b5fcc70140f12771273546dcc62f5342adf17727e172d8b10f68ed0f"
                + "7cdca7dfe9678aa133eaead95705cb0528d360ce3be2165bd188220f4bee4ed38cd010a3d28049d546c3b0277340ddbe"
                + "996b98436a475723853bfd244039c6304428c1501f033284380ece2a11ba17315d35e2bc4a5a47755cc398d71de7366d"
                + "67e26a266190f6293ea81754104774f0de2dd7d798c1315c828980953b4beb2b8efbbec697b2687baf6586a693e3b6e4"
                + "1e33570410be3831381e2e6cb316c092486a72c460d19bb794b2e93e69c4d41426e6644a4abb2a763ba7e4d82dadac0c"
                + "73ad40d28663f63b2b6ba89f4ba6fa1a")
    static let signatureSHA256 = bytes(
            "547308b79a7ea040fcb575f129b232b6d6913994a9070e52e03c444dafd05f9abc540734ddfffbf2cada6a6a9daf7bdc"
                + "90b7352725e1a300946785c16e4d671168ed8df5e04e14f737b3a9baffc2bb6091b87c0636dd19b2e6812e19c2fada3f"
                + "ac5fb9376a8296f7bb14e82c2b6d3b2ab61047578cccaad803f803191770325ca4accb3f9e2ef48e0eca997c8839413f"
                + "cf5a2b08024728effc182e90a7c8917410f991b345dd48dc09125f683513f1abd0a8ac60196a5c307a7020566083ed81"
                + "38cbe1e1eede028396b5dfd50aa3b36f779ec86ff601200cebbdaa729778af64b1bc39304631a59359d2f157bb89bd85"
                + "5035a034043503475b53691c2770c3e9")
    static let signatureSHA512 = bytes(
            "3e2cd7434a614302a641494d4b21b56b9656fbad0d88e851e1c3a0612a493688ab6dceffec1bdf093c76481ef80b8c22"
                + "12a5ad492b7f358e0bbad4253bac21f89a0d39a3be609310d2477b949c9d5fb02f9b45cfbf26c326b70d3c3f4be83b6b"
                + "c14f1c44f6176c702b929924433a55c458b2bdec09b64732745d67f7f8132a5c998f9720ff2fc6d02b8963fba62dbe21"
                + "65ff674a87f2b9e6d1af74c9b39685fdb116ea5353c4c318e6abd681e69050908e6b3f589ce3e58dd5e56a283c95cbf3"
                + "f781ff9c9591d5456e630af07e4c953f635ba050a63eae01cb2fad9f458dea3245c7149fd75be4bf178042c6c99b538c"
                + "3eb40160eaaaaf57e521c88a5d4a1d20")

    private static func bytes(_ hex: String) -> Data {
        Data(
            stride(from: 0, to: hex.count, by: 2).map { offset in
                let start = hex.index(hex.startIndex, offsetBy: offset)
                return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
            })
    }
}
