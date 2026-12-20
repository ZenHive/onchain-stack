#![cfg_attr(test, allow(clippy::unwrap_used))]

use alloy_consensus::SignableTransaction;
use alloy_primitives::{Address, Signature, U256, hex};
use alloy_rlp::Header;
use rustler::types::atom::Atom;
use serde_json::{Value, json};
use tempo_primitives::transaction::{KeyAuthorization, SignatureType};
use tempo_primitives::{AASigned, TempoSignature, TempoTransaction};

mod atoms {
    rustler::atoms! { ok, error }
}

type Result<T> = std::result::Result<T, String>;

fn signature(value: &Value) -> Result<TempoSignature> {
    if let Some(value) = value.as_str() {
        let bytes = hex::decode(value).map_err(|e| e.to_string())?;
        TempoSignature::from_bytes(&bytes).map_err(str::to_string)
    } else {
        serde_json::from_value(value.clone()).map_err(|e| e.to_string())
    }
}

fn transaction(value: &Value) -> Result<TempoTransaction> {
    let tx: TempoTransaction = serde_json::from_value(value.clone()).map_err(|e| e.to_string())?;
    Ok(tx)
}

// Local resource bound on the complete typed envelope, including the prefix.
const MAX_TRANSACTION_BYTES: usize = 1024 * 1024;

// tempo-primitives emits the service marker but its consensus decoder only
// accepts None or an RLP signature. Adapt that single marker before decoding;
// all transaction fields and signatures are decoded by tempo-primitives.
fn decode(bytes: &[u8]) -> Result<(AASigned, bool)> {
    if bytes.len() > MAX_TRANSACTION_BYTES {
        return Err("Tempo transaction exceeds 1 MiB".into());
    }
    if bytes.first() != Some(&0x76) {
        return Err("Not a Tempo transaction: expected 0x76 type prefix".into());
    }
    let mut body = &bytes[1..];
    let header = Header::decode(&mut body).map_err(|e| e.to_string())?;
    if !header.list || header.payload_length != body.len() {
        return Err("invalid transaction length".into());
    }
    let mut cursor = body;
    for _ in 0..11 {
        let h = Header::decode(&mut cursor).map_err(|e| e.to_string())?;
        cursor = cursor.get(h.payload_length..).ok_or("truncated field")?;
    }
    let placeholder = cursor.first() == Some(&0);
    let mut normalized = bytes[1..].to_vec();
    if placeholder {
        let offset = normalized.len() - cursor.len();
        normalized[offset] = 0x80;
    }
    let mut input = normalized.as_slice();
    let signed = AASigned::rlp_decode(&mut input).map_err(|e| e.to_string())?;
    if !input.is_empty() {
        return Err("trailing transaction bytes".into());
    }
    // Keep new upstream variants out of the Elixir codec until it can represent them.
    let supported = |kind| {
        matches!(
            kind,
            Some(SignatureType::Secp256k1 | SignatureType::P256 | SignatureType::WebAuthn)
        )
    };
    let tx = signed.tx();
    if !supported(signed.signature().primitive_signature_type())
        || tx
            .tempo_authorization_list
            .iter()
            .any(|auth| !supported(auth.signature().primitive_signature_type()))
        || tx.key_authorization.as_ref().is_some_and(|auth| {
            !supported(Some(auth.authorization().key_type))
                || !supported(auth.signature().primitive_signature_type())
        })
    {
        return Err("unsupported Tempo signature or key type".into());
    }
    let sig = signed.signature().clone();
    let mut tx = signed.strip_signature();
    if placeholder {
        tx.fee_payer_signature = Some(Signature::new(U256::ZERO, U256::ZERO, false));
    }
    Ok((tx.into_signed(sig), placeholder))
}

fn execute(request: Value) -> Result<Value> {
    let operation = request["operation"].as_str().ok_or("missing operation")?;
    if operation == "decode" {
        let raw = request["raw"].as_str().ok_or("missing raw")?;
        let prefix_len = if raw.starts_with("0x") || raw.starts_with("0X") {
            2
        } else {
            0
        };
        if raw.len() - prefix_len > 2 * MAX_TRANSACTION_BYTES {
            return Err("Tempo transaction exceeds 1 MiB".into());
        }
        let bytes = hex::decode(raw).map_err(|e| e.to_string())?;
        let (signed, placeholder) = decode(&bytes)?;
        return Ok(
            json!({"transaction": signed.tx(), "signature": signed.signature(), "placeholder": placeholder}),
        );
    }
    if operation == "key_hash" {
        let authorization: KeyAuthorization =
            serde_json::from_value(request["authorization"].clone()).map_err(|e| e.to_string())?;
        return Ok(json!(authorization.signature_hash()));
    }
    let tx = transaction(&request["transaction"])?;
    match operation {
        "prepare" => {
            let mut payload = Vec::new();
            tx.encode_for_signing(&mut payload);
            Ok(json!({"payload": hex::encode_prefixed(payload), "hash": tx.signature_hash()}))
        }
        "serialize" => {
            let signed = tx.into_signed(signature(&request["signature"])?);
            let mut bytes = Vec::new();
            if request["placeholder"].as_bool() == Some(true) {
                signed.encode_for_fee_payer_service(&mut bytes);
            } else {
                signed.eip2718_encode(&mut bytes);
            }
            Ok(json!(hex::encode_prefixed(bytes)))
        }
        "hash" => {
            let signed = tx.into_signed(signature(&request["signature"])?);
            if request["placeholder"].as_bool() == Some(true) {
                let mut bytes = Vec::new();
                signed.encode_for_fee_payer_service(&mut bytes);
                Ok(json!(alloy_primitives::keccak256(bytes)))
            } else {
                Ok(json!(signed.hash()))
            }
        }
        "sender" => {
            let sender = signature(&request["signature"])?
                .recover_signer(&tx.signature_hash())
                .map_err(|e| e.to_string())?;
            Ok(json!(sender))
        }
        "fee_hash" => {
            let sender: Address =
                serde_json::from_value(request["sender"].clone()).map_err(|e| e.to_string())?;
            Ok(json!(tx.fee_payer_signature_hash(sender)))
        }
        "fee_payer" => {
            let sender: Address =
                serde_json::from_value(request["sender"].clone()).map_err(|e| e.to_string())?;
            Ok(json!(
                tx.recover_fee_payer(sender).map_err(|e| e.to_string())?
            ))
        }
        _ => Err("unknown operation".into()),
    }
}

#[rustler::nif(schedule = "DirtyCpu")]
fn transaction_json(input: String) -> (Atom, String) {
    match serde_json::from_str(&input)
        .map_err(|e| e.to_string())
        .and_then(execute)
    {
        Ok(value) => (atoms::ok(), value.to_string()),
        Err(reason) => (atoms::error(), reason),
    }
}

rustler::init!("Elixir.Onchain.Tempo.Native");

#[cfg(test)]
mod tests {
    use super::*;

    const OX: &str = include_str!("../../../priv/verification/0x76/ox_vectors.json");
    const KEY: &str =
        include_str!("../../../priv/verification/0x76/tempo_primitives_key_authorization.json");

    // spec-tags: TEMPO-2, TEMPO-4, TEMPO-5
    #[test]
    fn independent_all_signature_vectors() {
        let fixture: Value = serde_json::from_str(include_str!(
            "../../../priv/verification/0x76/all_signatures.json"
        ))
        .unwrap();
        for (name, vector) in fixture["cases"].as_object().unwrap() {
            let (signed, placeholder) =
                decode(&hex::decode(vector["serialized"].as_str().unwrap()).unwrap()).unwrap();
            assert!(placeholder, "{name}");
            let mut request = json!({"transaction": signed.tx(), "signature": signed.signature(), "placeholder": placeholder});
            for (operation, expected) in [
                ("serialize", "serialized"),
                ("sender", "sender"),
                ("hash", "tx_hash"),
            ] {
                request["operation"] = json!(operation);
                assert_eq!(
                    execute(request.clone()).unwrap(),
                    vector[expected],
                    "{name}: {operation}"
                );
            }
            assert_eq!(
                signed.signature_hash().to_string(),
                vector["signing_hash"],
                "{name}"
            );
            let mut tx = signed.strip_signature();
            tx.fee_token = Some(fixture["fee_token"].as_str().unwrap().parse().unwrap());
            let sender = vector["sender"].as_str().unwrap().parse().unwrap();
            assert_eq!(
                tx.fee_payer_signature_hash(sender).to_string(),
                vector["fee_payer_hash"],
                "{name}"
            );
            if let Some(auth) = &tx.key_authorization {
                assert_eq!(
                    auth.signature_hash().to_string(),
                    vector["key_hash"],
                    "{name}"
                );
                tx.key_authorization = None;
                assert_ne!(
                    tx.fee_payer_signature_hash(sender).to_string(),
                    vector["fee_payer_hash"]
                );
            }
        }
    }

    #[test]
    fn canonical_vectors_round_trip_through_tempo_primitives() {
        let vectors: Value = serde_json::from_str(OX).unwrap();
        for vector in vectors["cases"].as_object().unwrap().values() {
            let bytes = hex::decode(vector["serialized"].as_str().unwrap()).unwrap();
            let (signed, placeholder) = decode(&bytes).unwrap();
            let mut encoded = Vec::new();
            if placeholder {
                signed.encode_for_fee_payer_service(&mut encoded);
            } else {
                signed.eip2718_encode(&mut encoded);
            }
            assert_eq!(encoded, bytes);
            assert_eq!(signed.signature_hash().to_string(), vector["sign_payload"]);
        }
    }

    #[test]
    fn key_authorization_commits_in_both_domains() {
        let vector: Value = serde_json::from_str(KEY).unwrap();
        let bytes = hex::decode(vector["serialized"].as_str().unwrap()).unwrap();
        let (signed, placeholder) = decode(&bytes).unwrap();
        assert!(placeholder);
        let mut tx = signed.strip_signature();
        assert!(tx.key_authorization.is_some());
        assert_eq!(tx.signature_hash().to_string(), vector["signing_hash"]);
        tx.fee_token = Some(
            "0x20c0000000000000000000000000000000000000"
                .parse()
                .unwrap(),
        );
        let sender: Address = vector["sender"].as_str().unwrap().parse().unwrap();
        let fee_hash = tx.fee_payer_signature_hash(sender);
        assert_eq!(fee_hash.to_string(), vector["fee_payer_hash"]);
        let preimage = hex::decode(vector["fee_payer_preimage"].as_str().unwrap()).unwrap();
        assert_eq!(alloy_primitives::keccak256(preimage), fee_hash);
        tx.key_authorization = None;
        assert_ne!(tx.signature_hash().to_string(), vector["signing_hash"]);
        assert_ne!(tx.fee_payer_signature_hash(sender), fee_hash);
    }

    #[test]
    fn size_limit_precedes_rlp_decoding() {
        let mut raw = vec![0x76; MAX_TRANSACTION_BYTES];
        assert_eq!(decode(&raw).unwrap_err(), "invalid transaction length");
        raw.push(0);
        assert_eq!(decode(&raw).unwrap_err(), "Tempo transaction exceeds 1 MiB");
    }

    #[test]
    fn size_limit_precedes_hex_decoding() {
        let digits = "z".repeat(2 * MAX_TRANSACTION_BYTES);
        for prefix in ["", "0x", "0X"] {
            let raw = format!("{prefix}{digits}00");
            let err = execute(json!({"operation": "decode", "raw": raw})).unwrap_err();
            assert_eq!(err, "Tempo transaction exceeds 1 MiB");
        }
    }

    #[test]
    fn rejects_configurable_account_sender_before_codec_conversion() {
        use tempo_primitives::transaction::{
            ConfigurableAccountConfig, ConfigurableAccountOwner, ConfigurableAccountSignature,
            PrimitiveSignature,
        };

        let vector: Value = serde_json::from_str(KEY).unwrap();
        let raw = hex::decode(vector["serialized"].as_str().unwrap()).unwrap();
        let (signed, _) = decode(&raw).unwrap();
        let config = ConfigurableAccountConfig {
            salt: Default::default(),
            version: 0,
            threshold: 1,
            owners: vec![ConfigurableAccountOwner {
                owner: Address::repeat_byte(1),
                weight: 1,
            }],
        };
        let approval = PrimitiveSignature::Secp256k1(Signature::new(U256::ONE, U256::ONE, false));
        let account = ConfigurableAccountSignature::try_new(
            config.derive_account().unwrap(),
            config,
            vec![approval],
        )
        .unwrap();
        let signature = TempoSignature::ConfigurableAccount(account);
        assert_eq!(signature.primitive_signature_type(), None);
        let mut encoded = Vec::new();
        signed
            .strip_signature()
            .into_signed(signature)
            .encode_for_fee_payer_service(&mut encoded);
        assert_eq!(
            decode(&encoded).unwrap_err(),
            "unsupported Tempo signature or key type"
        );
    }

    #[test]
    fn rejects_create_after_the_first_call() {
        let vector: Value = serde_json::from_str(KEY).unwrap();
        let raw = hex::decode(vector["serialized"].as_str().unwrap()).unwrap();
        let (signed, _) = decode(&raw).unwrap();
        let signature = signed.signature().clone();
        let mut tx = signed.strip_signature();
        let mut create = tx.calls[0].clone();
        create.to = alloy_primitives::TxKind::Create;
        tx.calls.push(create);
        let mut encoded = Vec::new();
        tx.into_signed(signature)
            .encode_for_fee_payer_service(&mut encoded);
        assert!(decode(&encoded).unwrap_err().contains("CREATE"));
    }

    #[test]
    fn malformed_envelopes_and_trailing_bytes_are_rejected() {
        let vectors: Value = serde_json::from_str(OX).unwrap();
        let raw = hex::decode(
            vectors["cases"]["fee_payer_placeholder"]["serialized"]
                .as_str()
                .unwrap(),
        )
        .unwrap();
        for end in 0..raw.len() {
            assert!(
                decode(&raw[..end]).is_err(),
                "accepted truncated envelope at {end}"
            );
        }
        let mut trailing = raw;
        trailing.push(0);
        assert!(decode(&trailing).is_err());
        assert!(decode(&[0x76, 0xc1, 0xc0]).is_err());
    }
}
