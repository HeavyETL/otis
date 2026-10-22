enum ModelArtifacts {
    static func primary(for model: ModelSpec) -> ModelArtifact? {
        primaryArtifacts.first {
            $0.repository == model.engineID
                && $0.revision == model.revision
        }
    }

    static func tokenizer(for model: ModelSpec) -> ModelArtifact? {
        switch model.id {
        case "whisper-base.en", "whisper-small.en":
            englishTokenizer
        case "whisper-large-v3-turbo":
            multilingualTokenizer
        default:
            nil
        }
    }

    static let englishTokenizer = ModelArtifact(
        repository: "openai/whisper-medium.en",
        revision: "2e98eb6279edf5095af0c8dedb36bdec0acd172b",
        files: [
            gitFile(
                "tokenizer.json",
                2_405_679,
                "b5bd266de2f9b9a68efe13fb48ac6830ca71c0bb"
            ),
            gitFile(
                "tokenizer_config.json",
                805,
                "6b53d4f2b480c9267ffc419c7628159d25f3072a"
            ),
            gitFile(
                "special_tokens_map.json",
                1_830,
                "7e6b5b4f006274b7085b597005a9ad73c639eb80"
            ),
            gitFile(
                "added_tokens.json",
                34_604,
                "0b661e7eeafa60f4366f802cc18d99a08574861c"
            ),
            gitFile(
                "vocab.json",
                798_156,
                "84ef7fb594b5c0979e48bdeddb60a0adef33df0b"
            ),
            gitFile(
                "merges.txt",
                456_318,
                "226b0752cac7789c48f0cb3ec53eda48b7be36cc"
            ),
            gitFile(
                "normalizer.json",
                52_666,
                "dd6ae819ad738ac1a546e9f9282ef325c33b9ea0"
            ),
            gitFile(
                "generation_config.json",
                1_947,
                "025030a7a902c19626f704dd56329ae2d162762b"
            ),
        ]
    )

    static let multilingualTokenizer = ModelArtifact(
        repository: "openai/whisper-large-v3",
        revision: "06f233fe06e710322aca913c1bc4249a0d71fce1",
        files: [
            gitFile(
                "tokenizer.json",
                2_480_617,
                "3a5e2ba63acdcac9a19ba56cf9bd27f185bfff61"
            ),
            gitFile(
                "tokenizer_config.json",
                282_843,
                "06ffdc8308eae6bb7bd1fdd81e94b0a881a539ab"
            ),
            gitFile(
                "special_tokens_map.json",
                2_072,
                "3c18e97162d572f2b1d62e7e1c7b805f1be11dbe"
            ),
            gitFile(
                "added_tokens.json",
                34_648,
                "1b33526d33aaa60d79f78ae8651dae50b730185a"
            ),
            gitFile(
                "vocab.json",
                1_036_558,
                "0f3456460629e21d559c6daa23ab6ce3644e8271"
            ),
            gitFile(
                "merges.txt",
                493_869,
                "6038932a2a1f09a66991b1c2adae0d14066fa29e"
            ),
            gitFile(
                "normalizer.json",
                52_666,
                "dd6ae819ad738ac1a546e9f9282ef325c33b9ea0"
            ),
            gitFile(
                "generation_config.json",
                3_903,
                "f3294dfe3654ac4e362570867369ec48104af59f"
            ),
        ]
    )

    static let silero = ModelArtifact(
        repository: "mlx-community/silero-vad",
        revision: "7bc17f22d3c0451bd3a6cd71e759b009271ff49a",
        files: [
            gitFile(
                "config.json",
                549,
                "af83a8c743562a75af3edad522a6c94d1f885115"
            ),
            lfsFile(
                "model.safetensors",
                2_179_454,
                "185e0bc3ee2c48ce425a37209fe917a1"
                    + "aca22ab6b85799430dd1b4894087a8b8"
            ),
        ]
    )

    static var all: [ModelArtifact] {
        primaryArtifacts + [englishTokenizer, multilingualTokenizer, silero]
    }

    private static let whisperBase = ModelArtifact(
        repository: "mlx-community/whisper-base.en-fp16",
        revision: "98143d246044b237c55a7ed46740fb7853d1e5a0",
        files: [
            gitFile(
                "config.json",
                262,
                "c157cd2e29780453ade19189a9e7eb15d96bd42e"
            ),
            lfsFile(
                "model.safetensors",
                143_675_823,
                "e6ec0d7383b6d51186de4ff8402bde2a"
                    + "d424fb8784c99ae8d51dfc15116dd885"
            ),
        ]
    )

    private static let parakeet = ModelArtifact(
        repository: "NielsPeter/parakeet-tdt-0.6b-v3-mlx-bf16",
        revision: "3bb541a66cce1e294603e14611568c2d0a9c9843",
        files: [
            gitFile(
                "config.json",
                244_093,
                "4f469c2e92c981861f7ce6bcd940e608401d931e"
            ),
            lfsFile(
                "model.safetensors",
                1_254_184_375,
                "77f8ac63bc6df3cf31cff8c6a1ea045c"
                    + "8c964de5ccee257fd54152cd9eaa091b"
            ),
        ]
    )

    private static let cohere8Bit = ModelArtifact(
        repository: "beshkenadze/cohere-transcribe-03-2026-mlx-8bit",
        revision: "d1f843476f84846e6fe7aa58a6033f17882f0ec9",
        files: cohereFiles(
            configOID: "a8d13de3ecca82362c0756a92fc181e8cdbac5a0",
            weightsSize: 2_418_031_831,
            weightsOID:
                "bd1edbe982f47d22e64ba5723a4204b4"
                + "3ca93ea703b18946160d44ec26c83ab9"
        )
    )

    private static let whisperSmall = ModelArtifact(
        repository: "mlx-community/whisper-small.en-fp16",
        revision: "f8ff44ec66c4b1748fb2e3eb13b3b521a0bdfea8",
        files: [
            gitFile(
                "config.json",
                266,
                "0ab1faf5d15595c7aa7759fdc4ef021a8443fa23"
            ),
            lfsFile(
                "model.safetensors",
                481_213_970,
                "36375db96d2900eceb62ed9fe43dec238"
                    + "54266adc6d7ad827f661b81fb0893b4"
            ),
        ]
    )

    private static let whisperTurbo = ModelArtifact(
        repository: "mlx-community/whisper-large-v3-turbo",
        revision: "a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb",
        files: [
            gitFile(
                "config.json",
                268,
                "6ac9a52a28f70a2e5681c250a470eca6e9c8cc3e"
            ),
            lfsFile(
                "weights.safetensors",
                1_613_977_612,
                "951ed3fc1203e6a62467abb2144a96ce7"
                    + "eafca8fa77e3704fdb8635ff3e7f8a6"
            ),
        ]
    )

    private static let cohere4Bit = ModelArtifact(
        repository: "beshkenadze/cohere-transcribe-03-2026-mlx-4bit",
        revision: "104bc4391b5b1a12b040859793d7148525e1a08c",
        files: cohereFiles(
            configOID: "5c361c4617ea16b51239444b8ec8ebb0095f46b0",
            weightsSize: 1_505_114_042,
            weightsOID:
                "5284ab5b678da720da092604323c7ce82"
                + "cffe544e42b2da95064fbc85e281609"
        )
    )

    private static let primaryArtifacts = [
        whisperBase,
        parakeet,
        cohere8Bit,
        whisperSmall,
        whisperTurbo,
        cohere4Bit,
        barkClean,
    ]

    private static let barkClean = ModelArtifact(
        repository: "ConwayResearch/Underdog-Bark-3.0-Clean",
        revision: "6d34ed8639b2b9a33e764acf06748519bbb950cf",
        files: [
            lfsFile(
                "model.bark",
                179_458_613,
                "b67ca90d94b79a36af4616f1cb3f2418"
                    + "84925de7aa9f3e673a8d5c6c4cfd3436"
            ),
            gitFile(
                "mlx/config.json",
                237_042,
                "6cfd6a00307dffbdf587ed6399aeacae44eedad3"
            ),
            lfsFile(
                "mlx/tokenizer.model",
                360_621,
                "5f16692abe03349cab19d6b878b2a3ab"
                    + "1249183586363d1625b5b6f163596d18"
            ),
            gitFile(
                "mlx/tokenizer.vocab",
                101_024,
                "3fa4c819f33b03e876ce33c0aa34866ed2b5e17a"
            ),
            gitFile(
                "mlx/vocab.txt",
                46_772,
                "d2fc51742d86127c241018b728e72b3a336225a1"
            ),
            gitFile(
                "NOTICE",
                615,
                "e04476c23fbce7fc6dc485982705328a940dac78"
            ),
        ],
        unpack: .bark4Bit
    )

    private static func cohereFiles(
        configOID: String,
        weightsSize: Int64,
        weightsOID: String
    ) -> [ModelArtifact.File] {
        [
            gitFile("config.json", 4_336, configOID),
            lfsFile("model.safetensors", weightsSize, weightsOID),
            lfsFile(
                "tokenizer.model",
                492_827,
                "6d21e6a83b2d0d3e1241a7817e4bef8e"
                    + "b63bcb7cfe4a2675af9a35ff3bbf0e14"
            ),
            gitFile(
                "tokenizer_config.json",
                48_141,
                "51aad8a4f2c2baf7bb8040f189006de9c2dac462"
            ),
        ]
    }

    private static func gitFile(
        _ path: String,
        _ size: Int64,
        _ checksum: String
    ) -> ModelArtifact.File {
        ModelArtifact.File(
            path: path,
            size: size,
            checksum: .gitBlobSHA1(checksum)
        )
    }

    private static func lfsFile(
        _ path: String,
        _ size: Int64,
        _ checksum: String
    ) -> ModelArtifact.File {
        ModelArtifact.File(
            path: path,
            size: size,
            checksum: .sha256(checksum)
        )
    }
}
