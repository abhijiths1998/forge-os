// SPDX-License-Identifier: AGPL-3.0-or-later
// Translated to Rust and changed from Odysseus
// (https://github.com/odysseus-dev/odysseus), services/hwfit/kv_cache.py at
// commit 2594a672: bytes_per_token. 2027. cached_values is Forge's.

//! How much memory a model's context takes: one key and one value vector per
//! attention head, layer and token.

/// Their GB: 1024^3 bytes.
pub const GB: f64 = 1_073_741_824.0;

/// 16-bit bytes per token for each billion active parameters, when the layout
/// is not known.
const TYPICAL_BYTES_PER_BILLION: f64 = 16_384.0;

/// Bytes per stored value, block headers included.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CacheType {
    F16,
    Q8,
    Q4,
}

impl CacheType {
    pub fn bytes(self) -> f64 {
        match self {
            CacheType::F16 => 2.0,
            CacheType::Q8 => 34.0 / 32.0,
            CacheType::Q4 => 18.0 / 32.0,
        }
    }

    /// The name llama.cpp's --cache-type-k takes.
    pub fn name(self) -> &'static str {
        match self {
            CacheType::F16 => "f16",
            CacheType::Q8 => "q8_0",
            CacheType::Q4 => "q4_0",
        }
    }
}

/// The values a token keeps when only `kv_layers` of the `layers` cache it:
/// the rest are recurrent or look at a fixed window. Without that fact, all of
/// them, which is more than enough.
pub fn cached_values(
    values_per_token: Option<u64>,
    layers: u32,
    kv_layers: Option<u32>,
) -> Option<u64> {
    let values = values_per_token?;
    Some(match kv_layers {
        Some(k) if k > 0 && k < layers => values * u64::from(k) / u64::from(layers),
        _ => values,
    })
}

/// Bytes one token of context takes, from the layout or else the rule of thumb.
pub fn bytes_per_token(
    kv_values_per_token: Option<u64>,
    active_params_b: f64,
    cache: CacheType,
) -> f64 {
    match kv_values_per_token {
        Some(values) if values > 0 => values as f64 * cache.bytes(),
        _ => active_params_b.max(0.0) * TYPICAL_BYTES_PER_BILLION * cache.bytes() / 2.0,
    }
}
