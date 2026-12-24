//! Local EVM execution for Elixir, backed by [revm].
//!
//! This crate is the native half of `Onchain.EVM`. It forks live chain state
//! from a JSON-RPC endpoint via alloy's `AlloyDB`, executes calls or
//! transactions against that fork in-process, and encodes the result back as
//! Erlang terms. Nothing is broadcast; the fork is discarded when the NIF call
//! returns.
//!
//! # Exposed NIFs
//!
//! | NIF | Purpose |
//! |-----|---------|
//! | `nif_simulate_call` | Read-only `eth_call`-shaped execution -> raw output hex |
//! | `nif_simulate_transaction` | Full transaction -> success flag, gas used, output, logs |
//! | `nif_simulate_batch` | Several calls against one shared fork, sequentially |
//!
//! All three are dirty-IO NIFs: forking issues blocking RPC reads for every
//! account and storage slot the execution touches.
//!
//! # Parameters and errors
//!
//! Parameters arrive as an Erlang map of string keys (see `get_string_param`
//! and friends). Input validation is the Elixir layer's job — `Onchain.EVM.Params`
//! rejects malformed options with tagged atoms before the boundary is crossed,
//! so failures reaching this crate are execution or transport failures, not
//! caller typos.
//!
//! Errors are encoded from `EvmError` into `{:error, {tag, message}}` with
//! tags `:evm_revert`, `:evm_error`, `:fork_error` and `:timeout`. Transport
//! failures are classified by walking the error source chain down to the
//! underlying `reqwest::Error` (see `classify_transport_error`), so a connect
//! refusal is retryable `:fork_error` and a deadline is `:timeout`.
//!
//! # Fork revision
//!
//! The EVM revision (`SpecId`) is derived from the forked block unless the
//! caller supplies `spec_id`. `eth_chainId` selects a hardfork schedule:
//! Ethereum mainnet (chain id 1) activates by block number; OP Mainnet (10)
//! and Base (8453) activate by header timestamp. Any other chain id is
//! rejected as `:fork_error` rather than silently executing under mainnet
//! rules — pass `spec_id` to select a revision explicitly. An unknown
//! `spec_id` is also `:fork_error`; it never falls back to a default
//! revision. Amsterdam is not yet scheduled on mainnet, so blocks at or
//! after Osaka execute as Osaka.
//!
//! [revm]: https://docs.rs/revm

// `cargo clippy --all-targets` lints #[cfg(test)] modules too, including
// semantics_verification (gated at its `mod` declaration, not in-file).
#![cfg_attr(test, allow(clippy::unwrap_used))]

use rustler::{Encoder, Env, NifResult, Term};
use std::collections::HashMap;
use std::str::FromStr;
use std::time::Duration;

use alloy_eips::BlockId;
use alloy_primitives::{Address, Bytes, U256};
use alloy_provider::Provider;
use revm::{
    bytecode::Bytecode,
    context::{BlockEnv, CfgEnv, TxEnv},
    context_interface::result::{ExecutionResult, Output},
    primitives::{hardfork::SpecId, TxKind},
    Context, Database, DatabaseRef, ExecuteCommitEvm, ExecuteEvm, MainBuilder, MainContext,
};
use revm_database::{AlloyDB, CacheDB, WrapDatabaseAsync};

// Hard-coded TCP connect ceiling. Per-request total timeout (connect through
// response body completion, per `reqwest::ClientBuilder::timeout`) is
// caller-controlled via the `timeout_ms` NIF param (defaults below).
const DEFAULT_TIMEOUT_MS: u64 = 30_000;
const DEFAULT_CONNECT_TIMEOUT_MS: u64 = 5_000;

// Ethereum mainnet chain id (`eth_chainId`).
const ETHEREUM_MAINNET_CHAIN_ID: u64 = 1;
const OPTIMISM_MAINNET_CHAIN_ID: u64 = 10;
const BASE_MAINNET_CHAIN_ID: u64 = 8453;

// Ethereum mainnet hardfork activation blocks.
//
// Pre-merge upgrades activate by block number (EIP-6953). Post-merge upgrades
// activate by timestamp; the entries below are the first execution-layer block
// of each timestamp, matching revm's `SpecId` comments and verified against
// mainnet headers. Amsterdam has no activation block yet and is therefore
// never selected.
const MAINNET_HARDFORK_BLOCKS: &[(u64, SpecId)] = &[
    (0, SpecId::FRONTIER),
    (1_150_000, SpecId::HOMESTEAD),
    (2_463_000, SpecId::TANGERINE),
    (2_675_000, SpecId::SPURIOUS_DRAGON),
    (4_370_000, SpecId::BYZANTIUM),
    (7_280_000, SpecId::PETERSBURG),
    (9_069_000, SpecId::ISTANBUL),
    (12_244_000, SpecId::BERLIN),
    (12_965_000, SpecId::LONDON),
    (15_537_394, SpecId::MERGE),
    (17_034_870, SpecId::SHANGHAI),
    (19_426_587, SpecId::CANCUN),
    (22_431_084, SpecId::PRAGUE),
    (23_935_694, SpecId::OSAKA),
];

// OP-Stack / Base hardforks that change the Ethereum execution SpecId.
// Intermediate OP forks (Delta, Fjord, Granite, Holocene, Jovian, Beryl)
// do not change SpecId and are omitted. Activation is by timestamp
// (OP-Stack network upgrades), never by L2 block number — applying
// MAINNET_HARDFORK_BLOCKS to an L2 block number would select the wrong
// revision. Mapping: Bedrock/Regolith→MERGE, Canyon→SHANGHAI,
// Ecotone→CANCUN, Isthmus→PRAGUE, Azul (Base) / Karst (OP)→OSAKA.
// Sources: alloy-op-hardforks Base/OP constants; Base `into_eth_spec`
// (base/crates/common/chains/src/upgrade.rs); docs.optimism.io Karst;
// BaseHub Azul activation 2026-05-28 18:00:00 UTC.
const OP_MAINNET_HARDFORK_TIMESTAMPS: &[(u64, SpecId)] = &[
    (0, SpecId::MERGE),
    (1_704_992_401, SpecId::SHANGHAI),
    (1_710_374_401, SpecId::CANCUN),
    (1_746_806_401, SpecId::PRAGUE),
    (1_783_526_401, SpecId::OSAKA),
];

const BASE_MAINNET_HARDFORK_TIMESTAMPS: &[(u64, SpecId)] = &[
    (0, SpecId::MERGE),
    (1_704_992_401, SpecId::SHANGHAI),
    (1_710_374_401, SpecId::CANCUN),
    (1_746_806_401, SpecId::PRAGUE),
    (1_779_991_200, SpecId::OSAKA),
];

fn spec_from_schedule(schedule: &[(u64, SpecId)], cursor: u64) -> SpecId {
    schedule
        .iter()
        .rev()
        .find(|(activation, _)| cursor >= *activation)
        .map(|(_, spec)| *spec)
        .expect("every schedule starts at 0")
}

fn spec_id_for_fork(chain_id: u64, block_number: u64, timestamp: u64) -> Result<SpecId, EvmError> {
    match chain_id {
        ETHEREUM_MAINNET_CHAIN_ID => Ok(spec_from_schedule(MAINNET_HARDFORK_BLOCKS, block_number)),
        OPTIMISM_MAINNET_CHAIN_ID => {
            Ok(spec_from_schedule(OP_MAINNET_HARDFORK_TIMESTAMPS, timestamp))
        }
        BASE_MAINNET_CHAIN_ID => Ok(spec_from_schedule(BASE_MAINNET_HARDFORK_TIMESTAMPS, timestamp)),
        _ => Err(EvmError::ForkError(format!(
            "unsupported chain id {chain_id}: hardfork schedule is known for Ethereum mainnet (chain id {ETHEREUM_MAINNET_CHAIN_ID}), OP Mainnet (chain id {OPTIMISM_MAINNET_CHAIN_ID}), and Base (chain id {BASE_MAINNET_CHAIN_ID}); pass spec_id to select a revision"
        ))),
    }
}

fn parse_caller_spec_id(name: &str) -> Result<SpecId, EvmError> {
    SpecId::from_str(name).map_err(|_| {
        EvmError::ForkError(format!(
            "unknown spec_id {name:?}: expected a revm SpecId name (Frontier, Homestead, Tangerine, Spurious, Byzantium, Petersburg, Istanbul, Berlin, London, Merge, Shanghai, Cancun, Prague, Osaka, Amsterdam)"
        ))
    })
}

fn resolve_fork_spec_id(
    caller_spec_id: Option<&str>,
    chain_id: u64,
    block_number: u64,
    timestamp: u64,
) -> Result<SpecId, EvmError> {
    match caller_spec_id {
        Some(name) => parse_caller_spec_id(name),
        None => spec_id_for_fork(chain_id, block_number, timestamp),
    }
}

fn configure_fork_cfg(cfg: &mut CfgEnv, spec_id: SpecId, chain_id: u64, disable_nonce_check: bool) {
    cfg.set_spec_and_mainnet_gas_params(spec_id);
    cfg.chain_id = chain_id;
    cfg.disable_nonce_check = disable_nonce_check;
    cfg.disable_base_fee = true;
}

mod atoms {
    rustler::atoms! {
        ok,
        error,
        evm_revert,
        evm_error,
        fork_error,
        timeout,

        // Result map keys
        success,
        gas_used,
        output,
        logs,
        address,
        topics,
        data,
    }
}

// --- NIF entry points ---

#[rustler::nif(schedule = "DirtyIo")]
fn nif_simulate_call<'a>(env: Env<'a>, params: HashMap<String, Term<'a>>) -> NifResult<Term<'a>> {
    match guard_fork(|| do_simulate_call(&params)) {
        Ok(hex_output) => Ok((atoms::ok(), hex_output).encode(env)),
        Err(err) => Ok(encode_error(env, err)),
    }
}

#[rustler::nif(schedule = "DirtyIo")]
fn nif_simulate_transaction<'a>(
    env: Env<'a>,
    params: HashMap<String, Term<'a>>,
) -> NifResult<Term<'a>> {
    match guard_fork(|| do_simulate_transaction(&params)) {
        Ok(result) => Ok((atoms::ok(), result).encode(env)),
        Err(err) => Ok(encode_error(env, err)),
    }
}

#[rustler::nif(schedule = "DirtyIo")]
fn nif_simulate_batch<'a>(env: Env<'a>, params: HashMap<String, Term<'a>>) -> NifResult<Term<'a>> {
    match guard_fork(|| do_simulate_batch(&params)) {
        Ok(results) => Ok((atoms::ok(), results).encode(env)),
        Err(err) => Ok(encode_error(env, err)),
    }
}

rustler::init!("Elixir.Onchain.EVM");

// --- Error types ---

#[derive(Debug)]
enum EvmError {
    Revert(String),
    ExecutionError(String),
    ForkError(String),
    Timeout(String),
}

// Lazy state reads can issue RPCs throughout execution. Discard the entire
// fork on unwind and never forward the panic payload to the caller.
fn guard_fork<T>(
    run: impl FnOnce() -> Result<T, EvmError> + std::panic::UnwindSafe,
) -> Result<T, EvmError> {
    std::panic::catch_unwind(run)
        .unwrap_or_else(|_| Err(EvmError::ForkError("fork RPC panicked".into())))
}

fn encode_error_tag(err: &EvmError) -> &'static str {
    match err {
        EvmError::Revert(_) => "evm_revert",
        EvmError::ExecutionError(_) => "evm_error",
        EvmError::ForkError(_) => "fork_error",
        EvmError::Timeout(_) => "timeout",
    }
}

fn encode_error<'a>(env: Env<'a>, err: EvmError) -> Term<'a> {
    let tag = match encode_error_tag(&err) {
        "evm_revert" => atoms::evm_revert(),
        "evm_error" => atoms::evm_error(),
        "fork_error" => atoms::fork_error(),
        "timeout" => atoms::timeout(),
        other => unreachable!("encode_error_tag is exhaustive, got {other}"),
    };
    let msg = match err {
        EvmError::Revert(msg)
        | EvmError::ExecutionError(msg)
        | EvmError::ForkError(msg)
        | EvmError::Timeout(msg) => msg,
    };
    (atoms::error(), (tag, msg)).encode(env)
}

// Maps a transport / RPC error from `evm.transact()` to the right EvmError
// variant (Task 49). alloy/revm reformat the underlying `reqwest::Error` in their
// Display impls, so a string match on the top-level message is brittle. Instead we
// walk the `std::error::Error` source chain and recover the original
// `reqwest::Error` — alloy preserves it as a downcastable `#[source]` boxed error
// (`TransportErrorKind::Custom`), reached through revm's `EVMError::Database` and
// alloy's `#[error(transparent)]` `RpcError::Transport`. `is_timeout()` /
// `is_connect()` then classify precisely:
//   - timeout (per-request or connect ceiling) -> `:timeout`
//   - connect failure (refused / DNS / unreachable) -> `:fork_error` (retryable infra)
// Display-string heuristics remain only as a fallback if no `reqwest::Error` is
// found in the chain (e.g. a future alloy version that stops preserving it).
fn classify_transport_error<E: std::error::Error + 'static>(err: E) -> EvmError {
    let msg = error_chain_string(&err);

    let mut source: Option<&(dyn std::error::Error + 'static)> = Some(&err);
    while let Some(e) = source {
        if let Some(re) = e.downcast_ref::<reqwest::Error>() {
            // Order matters: a connect-phase timeout reports both, and we want
            // `:timeout` for it. A pure connection refusal is `is_connect()` only.
            if re.is_timeout() {
                return EvmError::Timeout(msg);
            }
            if re.is_connect() {
                return EvmError::ForkError(msg);
            }
        }
        source = e.source();
    }

    let lower = msg.to_lowercase();
    if lower.contains("operation timed out")
        || lower.contains("deadline")
        || lower.contains("timed out")
    {
        EvmError::Timeout(msg)
    } else if lower.contains("error sending request")
        || lower.contains("connect")
        || lower.contains("dns error")
    {
        EvmError::ForkError(msg)
    } else {
        EvmError::ExecutionError(msg)
    }
}

// Renders an error plus its full source chain into one string. alloy/revm Display
// impls drop the underlying detail (a timeout surfaces only as "database error:
// error sending request for url ..."), so we append each distinct source link to
// keep markers like "operation timed out" in the message returned to Elixir.
fn error_chain_string<E: std::error::Error>(err: &E) -> String {
    let mut out = err.to_string();
    let mut source = err.source();
    while let Some(s) = source {
        let link = s.to_string();
        if !out.contains(&link) {
            out.push_str(": ");
            out.push_str(&link);
        }
        source = s.source();
    }
    // RPC errors can echo URLs even when the HTTP client strips its own.
    // Redact the entire token, including URLs embedded in JSON or parentheses.
    let contains_url = |text: &str| {
        text.contains("://")
            || text.contains(r":\/\/")
            || text
                .as_bytes()
                .windows(9)
                .any(|s| s.eq_ignore_ascii_case(b"%3A%2F%2F"))
    };
    if !contains_url(&out) {
        return out;
    }
    out.split_whitespace()
        .map(|word| {
            if contains_url(word) {
                "[redacted URL]"
            } else {
                word
            }
        })
        .collect::<Vec<_>>()
        .join(" ")
}

// --- Result types for Erlang encoding ---

#[derive(Debug)]
struct TxResult {
    success: bool,
    gas_used: u64,
    output: String,
    logs: Vec<LogEntry>,
}

#[derive(Debug)]
struct LogEntry {
    address: String,
    topics: Vec<String>,
    data: String,
}

impl Encoder for TxResult {
    fn encode<'a>(&self, env: Env<'a>) -> Term<'a> {
        let log_terms: Vec<Term<'a>> = self.logs.iter().map(|l| l.encode(env)).collect();
        // map_put on a fresh map with valid encoded terms cannot fail
        let mut map = rustler::Term::map_new(env);
        map = map
            .map_put(atoms::success().encode(env), self.success.encode(env))
            .expect("map_put with valid terms");
        map = map
            .map_put(atoms::gas_used().encode(env), self.gas_used.encode(env))
            .expect("map_put with valid terms");
        map = map
            .map_put(atoms::output().encode(env), self.output.encode(env))
            .expect("map_put with valid terms");
        map = map
            .map_put(atoms::logs().encode(env), log_terms.encode(env))
            .expect("map_put with valid terms");
        map
    }
}

impl Encoder for LogEntry {
    fn encode<'a>(&self, env: Env<'a>) -> Term<'a> {
        // map_put on a fresh map with valid encoded terms cannot fail
        let mut map = rustler::Term::map_new(env);
        map = map
            .map_put(atoms::address().encode(env), self.address.encode(env))
            .expect("map_put with valid terms");
        map = map
            .map_put(atoms::topics().encode(env), self.topics.encode(env))
            .expect("map_put with valid terms");
        map = map
            .map_put(atoms::data().encode(env), self.data.encode(env))
            .expect("map_put with valid terms");
        map
    }
}

// --- Parameter extraction helpers ---

fn get_string_param<'a>(params: &HashMap<String, Term<'a>>, key: &str) -> Result<String, EvmError> {
    params
        .get(key)
        .ok_or_else(|| EvmError::ExecutionError(format!("missing param: {}", key)))
        .and_then(|t| {
            t.decode::<String>()
                .map_err(|_| EvmError::ExecutionError(format!("invalid param type: {}", key)))
        })
}

fn get_optional_string_param<'a>(
    params: &HashMap<String, Term<'a>>,
    key: &str,
) -> Result<Option<String>, EvmError> {
    match params.get(key) {
        None => Ok(None),
        Some(t) => t
            .decode::<String>()
            .map(Some)
            .map_err(|_| EvmError::ExecutionError(format!("invalid param type: {}", key))),
    }
}

fn get_optional_u64_param<'a>(
    params: &HashMap<String, Term<'a>>,
    key: &str,
) -> Result<Option<u64>, EvmError> {
    match params.get(key) {
        None => Ok(None),
        Some(t) => t
            .decode::<u64>()
            .map(Some)
            .map_err(|_| EvmError::ExecutionError(format!("invalid param type: {}", key))),
    }
}

// --- Hex conversion helpers ---

fn decode_hex_to_bytes(hex_str: &str) -> Result<Vec<u8>, EvmError> {
    let stripped = hex_str.strip_prefix("0x").unwrap_or(hex_str);
    hex::decode(stripped).map_err(|e| EvmError::ExecutionError(format!("invalid hex: {}", e)))
}

fn decode_hex_to_address(hex_str: &str) -> Result<Address, EvmError> {
    let bytes = decode_hex_to_bytes(hex_str)?;
    if bytes.len() != 20 {
        return Err(EvmError::ExecutionError(format!(
            "address must be 20 bytes, got {}",
            bytes.len()
        )));
    }
    Ok(Address::from_slice(&bytes))
}

fn decode_hex_to_u256(hex_str: &str) -> Result<U256, EvmError> {
    let stripped = hex_str.strip_prefix("0x").unwrap_or(hex_str);
    U256::from_str_radix(stripped, 16)
        .map_err(|e| EvmError::ExecutionError(format!("invalid U256 hex: {}", e)))
}

fn bytes_to_hex(bytes: &[u8]) -> String {
    format!("0x{}", hex::encode(bytes))
}

// --- Fork DB type alias ---

type HttpProvider = alloy_provider::DynProvider<alloy_provider::network::Ethereum>;
type ForkDB = CacheDB<WrapDatabaseAsync<AlloyDB<alloy_provider::network::Ethereum, HttpProvider>>>;

// --- EVM execution core ---

// Resolves block_number (u64) and block_tag (string) params into a BlockId.
// block_number takes precedence if both are present; defaults to latest.
fn parse_block_id(block_number: Option<u64>, block_tag: Option<&str>) -> Result<BlockId, EvmError> {
    match (block_number, block_tag) {
        (Some(n), _) => Ok(BlockId::number(n)),
        (None, Some(tag)) => match tag {
            "latest" => Ok(BlockId::latest()),
            "finalized" => Ok(BlockId::finalized()),
            "safe" => Ok(BlockId::safe()),
            "pending" => Ok(BlockId::pending()),
            "earliest" => Ok(BlockId::earliest()),
            other => Err(EvmError::ExecutionError(format!(
                "unknown block tag: {}",
                other
            ))),
        },
        (None, None) => Ok(BlockId::latest()),
    }
}

fn resolve_block_id<'a>(params: &HashMap<String, Term<'a>>) -> Result<BlockId, EvmError> {
    let block_number = get_optional_u64_param(params, "block_number")?;
    let block_tag = get_optional_string_param(params, "block_tag")?;
    parse_block_id(block_number, block_tag.as_deref())
}

// revm-database 43 drives `WrapDatabaseAsync` through `Handle::block_on`,
// which cannot poll IO or timers on a current_thread runtime (the lazy fork
// reads would hang). One worker thread owns the drivers instead.
fn build_fork_runtime() -> Result<tokio::runtime::Runtime, EvmError> {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(1)
        .enable_all()
        .build()
        .map_err(|e| EvmError::ForkError(format!("tokio runtime: {}", e)))
}

fn build_fork(
    rpc_url: &str,
    block_id: BlockId,
    timeout_ms: u64,
    connect_timeout_ms: u64,
    caller_spec_id: Option<&str>,
) -> Result<(ForkDB, BlockEnv, SpecId, u64), EvmError> {
    let rt = build_fork_runtime()?;

    let url: reqwest::Url = rpc_url
        .parse()
        .map_err(|e| EvmError::ForkError(format!("invalid RPC URL: {}", e)))?;

    let reqwest_client = reqwest::Client::builder()
        .timeout(Duration::from_millis(timeout_ms))
        .connect_timeout(Duration::from_millis(connect_timeout_ms))
        .build()
        .map_err(|e| EvmError::ForkError(format!("http client: {}", e)))?;

    let http = alloy_transport_http::Http::with_client(reqwest_client, url);
    let is_local = http.guess_local();
    let rpc_client = alloy_rpc_client::RpcClient::new(http, is_local);
    let provider = alloy_provider::ProviderBuilder::new()
        .connect_client(rpc_client)
        .erased();

    let (block, chain_id) = rt.block_on(async {
        let block = provider
            .get_block(block_id)
            .await
            .map_err(classify_transport_error)?
            .ok_or_else(|| EvmError::ForkError(format!("block not found: {block_id:?}")))?;
        let chain_id = provider
            .get_chain_id()
            .await
            .map_err(classify_transport_error)?;
        Ok::<_, EvmError>((block, chain_id))
    })?;
    let header = &block.header.inner;
    let spec_id = resolve_fork_spec_id(caller_spec_id, chain_id, header.number, header.timestamp)?;
    let block_env = BlockEnv {
        number: U256::from(header.number),
        beneficiary: header.beneficiary,
        timestamp: U256::from(header.timestamp),
        gas_limit: header.gas_limit,
        basefee: header.base_fee_per_gas.unwrap_or_default(),
        prevrandao: Some(header.mix_hash),
        ..Default::default()
    };

    let fork_block_id = if block_id.is_pending() {
        block_id
    } else {
        BlockId::number(header.number)
    };
    let alloy_db = AlloyDB::new(provider, fork_block_id);
    let wrapped_db = WrapDatabaseAsync::with_runtime(alloy_db, rt);
    let cache_db = CacheDB::new(wrapped_db);

    Ok((cache_db, block_env, spec_id, chain_id))
}

fn apply_state_overrides<'a>(
    db: &mut ForkDB,
    params: &HashMap<String, Term<'a>>,
) -> Result<(), EvmError> {
    let overrides_term = match params.get("state_overrides") {
        Some(t) => t,
        None => return Ok(()),
    };

    let overrides: HashMap<String, HashMap<String, String>> = overrides_term
        .decode()
        .map_err(|_| EvmError::ExecutionError("invalid state_overrides format".into()))?;

    apply_state_overrides_map(db, &overrides)
}

fn apply_state_overrides_map<ExtDB>(
    db: &mut CacheDB<ExtDB>,
    overrides: &HashMap<String, HashMap<String, String>>,
) -> Result<(), EvmError>
where
    ExtDB: DatabaseRef,
    ExtDB::Error: std::error::Error + 'static,
{
    for (addr_hex, fields) in overrides {
        let addr = decode_hex_to_address(addr_hex)?;

        let mut info = db
            .basic(addr)
            .map_err(classify_transport_error)?
            .unwrap_or_default();

        if let Some(balance_hex) = fields.get("balance") {
            info.balance = decode_hex_to_u256(balance_hex)?;
        }
        if let Some(nonce_str) = fields.get("nonce") {
            info.nonce = nonce_str
                .parse::<u64>()
                .map_err(|e| EvmError::ExecutionError(format!("invalid nonce: {}", e)))?;
        }
        if let Some(code_hex) = fields.get("code") {
            let code_bytes = decode_hex_to_bytes(code_hex)?;
            info.code = Some(Bytecode::new_raw(Bytes::from(code_bytes)));
        }

        db.insert_account_info(addr, info);

        if let Some(storage_json) = fields.get("storage") {
            let storage: HashMap<String, String> = serde_json::from_str(storage_json)
                .map_err(|e| EvmError::ExecutionError(format!("invalid storage JSON: {}", e)))?;
            for (slot_hex, val_hex) in &storage {
                let slot = decode_hex_to_u256(slot_hex)?;
                let val = decode_hex_to_u256(val_hex)?;
                db.insert_account_storage(addr, slot, val)
                    .map_err(|e| EvmError::ExecutionError(format!("storage insert: {}", e)))?;
            }
        }
    }

    Ok(())
}

// --- Common param extraction ---

#[derive(Debug)]
struct CallParams {
    to: Address,
    data: Vec<u8>,
    from: Address,
    value: U256,
    gas_limit: Option<u64>,
}

fn extract_call_params<'a>(params: &HashMap<String, Term<'a>>) -> Result<CallParams, EvmError> {
    let to_hex = get_string_param(params, "to")?;
    let data_hex = get_string_param(params, "data")?;
    let from_hex = get_optional_string_param(params, "from")?;
    let value_hex = get_optional_string_param(params, "value")?;
    let gas_limit = get_optional_u64_param(params, "gas_limit")?;

    decode_call(
        (to_hex, data_hex, from_hex, value_hex),
        Address::ZERO,
        gas_limit,
    )
}

type BatchCall = (String, String, Option<String>, Option<String>);

fn decode_call(
    (to, data, from, value): BatchCall,
    default_from: Address,
    gas_limit: Option<u64>,
) -> Result<CallParams, EvmError> {
    Ok(CallParams {
        to: decode_hex_to_address(&to)?,
        data: decode_hex_to_bytes(&data)?,
        from: from
            .as_deref()
            .map(decode_hex_to_address)
            .transpose()?
            .unwrap_or(default_from),
        value: value
            .as_deref()
            .map(decode_hex_to_u256)
            .transpose()?
            .unwrap_or_default(),
        gas_limit,
    })
}

fn build_tx(cp: &CallParams, data: Bytes, chain_id: u64) -> Result<TxEnv, EvmError> {
    build_tx_with_nonce(cp, data, chain_id, None)
}

fn build_tx_with_nonce(
    cp: &CallParams,
    data: Bytes,
    chain_id: u64,
    nonce: Option<u64>,
) -> Result<TxEnv, EvmError> {
    let mut tx = TxEnv::builder()
        .chain_id(Some(chain_id))
        .caller(cp.from)
        .kind(TxKind::Call(cp.to))
        .data(data)
        .value(cp.value);

    if let Some(gl) = cp.gas_limit {
        tx = tx.gas_limit(gl);
    }
    if let Some(nonce) = nonce {
        tx = tx.nonce(nonce);
    }

    tx.build()
        .map_err(|e| EvmError::ExecutionError(format!("invalid tx: {}", e)))
}

fn build_batch_tx(
    db: &mut impl Database<Error: std::error::Error + 'static>,
    mut call: CallParams,
    chain_id: u64,
) -> Result<TxEnv, EvmError> {
    // CacheDB fetches each sender lazily. transact_commit advances that sender's
    // nonce even on revert, so the cached account is the source of truth.
    let nonce = db
        .basic(call.from)
        .map_err(classify_transport_error)?
        .map(|info| info.nonce)
        .unwrap_or_default();
    let data = Bytes::from(std::mem::take(&mut call.data));
    build_tx_with_nonce(&call, data, chain_id, Some(nonce))
}

// --- ExecutionResult → TxResult ---

fn extract_tx_result(result: ExecutionResult) -> Result<TxResult, EvmError> {
    match result {
        ExecutionResult::Success {
            gas, logs, output, ..
        } => {
            let out_bytes = match output {
                Output::Call(b) => b,
                Output::Create(b, _) => b,
            };
            let log_entries = logs
                .iter()
                .map(|l| LogEntry {
                    address: bytes_to_hex(l.address.as_ref()),
                    topics: l
                        .topics()
                        .iter()
                        .map(|t| bytes_to_hex(t.as_ref()))
                        .collect(),
                    data: bytes_to_hex(l.data.data.as_ref()),
                })
                .collect();
            Ok(TxResult {
                success: true,
                gas_used: gas.tx_gas_used(),
                output: bytes_to_hex(&out_bytes),
                logs: log_entries,
            })
        }
        ExecutionResult::Revert { gas, output, .. } => Ok(TxResult {
            success: false,
            gas_used: gas.tx_gas_used(),
            output: bytes_to_hex(&output),
            logs: vec![],
        }),
        ExecutionResult::Halt { reason, .. } => {
            Err(EvmError::ExecutionError(format!("halt: {:?}", reason)))
        }
    }
}

// --- simulate_call ---

fn do_simulate_call<'a>(params: &HashMap<String, Term<'a>>) -> Result<String, EvmError> {
    let rpc_url = get_string_param(params, "rpc_url")?;
    let block_id = resolve_block_id(params)?;
    let timeout_ms = get_optional_u64_param(params, "timeout_ms")?.unwrap_or(DEFAULT_TIMEOUT_MS);
    let cp = extract_call_params(params)?;

    let caller_spec_id = get_optional_string_param(params, "spec_id")?;
    let (mut db, block_env, spec_id, chain_id) = build_fork(
        &rpc_url,
        block_id,
        timeout_ms,
        DEFAULT_CONNECT_TIMEOUT_MS,
        caller_spec_id.as_deref(),
    )?;
    apply_state_overrides(&mut db, params)?;

    let tx = build_tx(&cp, Bytes::from(cp.data.clone()), chain_id)?;
    let mut evm = Context::mainnet()
        .with_block(block_env)
        .with_db(&mut db)
        .modify_cfg_chained(|cfg| configure_fork_cfg(cfg, spec_id, chain_id, true))
        .build_mainnet();

    let result = evm.transact(tx).map_err(classify_transport_error)?;

    match result.result {
        ExecutionResult::Success { output, .. } => {
            let out_bytes = match output {
                Output::Call(b) => b,
                Output::Create(b, _) => b,
            };
            Ok(bytes_to_hex(&out_bytes))
        }
        ExecutionResult::Revert { output, .. } => Err(EvmError::Revert(bytes_to_hex(&output))),
        ExecutionResult::Halt { reason, .. } => {
            Err(EvmError::ExecutionError(format!("halt: {:?}", reason)))
        }
    }
}

// --- simulate_transaction ---

fn do_simulate_transaction<'a>(params: &HashMap<String, Term<'a>>) -> Result<TxResult, EvmError> {
    let rpc_url = get_string_param(params, "rpc_url")?;
    let block_id = resolve_block_id(params)?;
    let timeout_ms = get_optional_u64_param(params, "timeout_ms")?.unwrap_or(DEFAULT_TIMEOUT_MS);
    let cp = extract_call_params(params)?;

    let caller_spec_id = get_optional_string_param(params, "spec_id")?;
    let (mut db, block_env, spec_id, chain_id) = build_fork(
        &rpc_url,
        block_id,
        timeout_ms,
        DEFAULT_CONNECT_TIMEOUT_MS,
        caller_spec_id.as_deref(),
    )?;
    apply_state_overrides(&mut db, params)?;

    let tx = build_tx(&cp, Bytes::from(cp.data.clone()), chain_id)?;
    let mut evm = Context::mainnet()
        .with_block(block_env)
        .with_db(&mut db)
        .modify_cfg_chained(|cfg| configure_fork_cfg(cfg, spec_id, chain_id, true))
        .build_mainnet();

    let result = evm.transact(tx).map_err(classify_transport_error)?;

    extract_tx_result(result.result)
}

// --- simulate_batch ---

fn do_simulate_batch<'a>(params: &HashMap<String, Term<'a>>) -> Result<Vec<TxResult>, EvmError> {
    let rpc_url = get_string_param(params, "rpc_url")?;
    let block_id = resolve_block_id(params)?;
    let timeout_ms = get_optional_u64_param(params, "timeout_ms")?.unwrap_or(DEFAULT_TIMEOUT_MS);
    let from_hex = get_optional_string_param(params, "from")?;
    let gas_limit = get_optional_u64_param(params, "gas_limit")?;

    let from = match &from_hex {
        Some(h) => decode_hex_to_address(h)?,
        None => Address::ZERO,
    };

    let calls_term = params
        .get("calls")
        .ok_or_else(|| EvmError::ExecutionError("missing param: calls".into()))?;

    let calls: Vec<BatchCall> = calls_term.decode().map_err(|_| {
        EvmError::ExecutionError("expected batch tuples of {address, data, from, value}".into())
    })?;

    // An empty batch issues no RPC.
    if calls.is_empty() {
        return Ok(Vec::new());
    }

    let caller_spec_id = get_optional_string_param(params, "spec_id")?;
    let (mut db, block_env, spec_id, chain_id) = build_fork(
        &rpc_url,
        block_id,
        timeout_ms,
        DEFAULT_CONNECT_TIMEOUT_MS,
        caller_spec_id.as_deref(),
    )?;
    apply_state_overrides(&mut db, params)?;

    let mut results = Vec::with_capacity(calls.len());

    for call in calls {
        let cp = decode_call(call, from, gas_limit)?;
        let tx = build_batch_tx(&mut db, cp, chain_id)?;
        let mut evm = Context::mainnet()
            .with_block(block_env.clone())
            .with_db(&mut db)
            .modify_cfg_chained(|cfg| configure_fork_cfg(cfg, spec_id, chain_id, false))
            .build_mainnet();

        let result = evm.transact_commit(tx).map_err(classify_transport_error)?;

        // transact_commit returns ExecutionResult directly (not ResultAndState)
        results.push(extract_tx_result(result)?);
    }

    Ok(results)
}

#[cfg(test)]
mod semantics_verification;

#[cfg(test)]
mod tests {
    use super::*;

    const TEST_FROM_BYTE: u8 = 0x11;
    const TEST_TO_BYTE: u8 = 0x22;
    const TEST_GAS_LIMIT: u64 = 42_000;
    const TEST_NONCE: u64 = 3;
    const TEST_VALUE: u64 = 7;

    #[test]
    fn fork_runtime_construction_is_sub_millisecond() {
        // Task 33 spike: isolate the per-call runtime cost `build_fork` pays.
        let cold_start = std::time::Instant::now();
        drop(build_fork_runtime().expect("cold runtime"));
        let cold = cold_start.elapsed();

        for _ in 0..1_000 {
            drop(build_fork_runtime().expect("warmup runtime"));
        }

        const ITERS: usize = 10_000;
        let mut samples = Vec::with_capacity(ITERS);
        for _ in 0..ITERS {
            let start = std::time::Instant::now();
            let rt = build_fork_runtime().expect("runtime");
            samples.push(start.elapsed());
            drop(rt);
        }

        samples.sort();
        let median = samples[ITERS / 2];
        let p99 = samples[(ITERS * 99) / 100];
        let max = samples[ITERS - 1];
        eprintln!(
            "tokio fork runtime construction n={ITERS} cold={cold:?} median={median:?} p99={p99:?} max={max:?}"
        );

        assert!(
            median < Duration::from_millis(1),
            "median runtime construction {median:?} is not sub-millisecond"
        );
        assert!(
            cold < Duration::from_millis(5),
            "first runtime construction {cold:?} exceeds 5ms"
        );
    }

    // Each read awaits a tokio timer, like AlloyDB awaiting HTTP IO.
    struct TimerDb;

    impl revm::database_interface::DatabaseAsync for TimerDb {
        type Error = std::convert::Infallible;

        async fn basic_async(
            &mut self,
            _address: Address,
        ) -> Result<Option<revm::state::AccountInfo>, Self::Error> {
            tokio::time::sleep(Duration::from_millis(1)).await;
            Ok(Some(revm::state::AccountInfo {
                nonce: TEST_NONCE,
                ..Default::default()
            }))
        }

        async fn code_by_hash_async(
            &mut self,
            _code_hash: alloy_primitives::B256,
        ) -> Result<revm::state::Bytecode, Self::Error> {
            tokio::time::sleep(Duration::from_millis(1)).await;
            Ok(revm::state::Bytecode::default())
        }

        async fn storage_async(
            &mut self,
            _address: Address,
            _index: U256,
        ) -> Result<U256, Self::Error> {
            tokio::time::sleep(Duration::from_millis(1)).await;
            Ok(U256::from(TEST_VALUE))
        }

        async fn block_hash_async(
            &mut self,
            _number: u64,
        ) -> Result<alloy_primitives::B256, Self::Error> {
            tokio::time::sleep(Duration::from_millis(1)).await;
            Ok(alloy_primitives::B256::ZERO)
        }
    }

    #[test]
    fn fork_runtime_drives_sync_async_db_reads() {
        // Regression (revm 43): a current_thread runtime here hangs forever.
        let (tx, rx) = std::sync::mpsc::channel();
        let worker = std::thread::spawn(move || {
            let rt = build_fork_runtime().expect("runtime");
            let mut db = WrapDatabaseAsync::with_runtime(TimerDb, rt);
            let addr = Address::repeat_byte(TEST_TO_BYTE);
            let nonce = db.basic(addr).expect("basic").map(|info| info.nonce);
            let slot = db.storage(addr, U256::ZERO).expect("storage");
            // Runtime shutdown must also finish inside the deadline.
            drop(db);
            let _ = tx.send((nonce, slot));
        });
        let (nonce, slot) = rx
            .recv_timeout(Duration::from_secs(10))
            .expect("WrapDatabaseAsync read or runtime shutdown did not complete");
        worker.join().expect("fork runtime worker panicked");
        assert_eq!(nonce, Some(TEST_NONCE));
        assert_eq!(slot, U256::from(TEST_VALUE));
    }

    #[test]
    fn build_tx_preserves_call_params() {
        let from = Address::repeat_byte(TEST_FROM_BYTE);
        let to = Address::repeat_byte(TEST_TO_BYTE);
        let data = Bytes::from(vec![0xde, 0xad, 0xbe, 0xef]);
        let params = CallParams {
            to,
            data: data.to_vec(),
            from,
            value: U256::from(TEST_VALUE),
            gas_limit: Some(TEST_GAS_LIMIT),
        };

        let tx = build_tx(&params, data.clone(), BASE_MAINNET_CHAIN_ID).expect("valid tx");

        assert_eq!(tx.chain_id, Some(BASE_MAINNET_CHAIN_ID));
        assert_eq!(tx.caller, from);
        assert_eq!(tx.kind, TxKind::Call(to));
        assert_eq!(tx.data, data);
        assert_eq!(tx.value, U256::from(TEST_VALUE));
        assert_eq!(tx.gas_limit, TEST_GAS_LIMIT);
        assert_eq!(tx.nonce, 0);
    }

    #[test]
    fn batch_uses_committed_sender_nonces_and_per_call_value() {
        use revm::state::AccountInfo;
        let mut db = CacheDB::new(revm_database::EmptyDB::default());
        let alice = Address::repeat_byte(TEST_FROM_BYTE);
        let bob = Address::repeat_byte(TEST_TO_BYTE);
        let target = Address::repeat_byte(0x33);
        for (sender, nonce) in [(alice, 3), (bob, 9)] {
            db.insert_account_info(
                sender,
                AccountInfo::default()
                    .with_nonce(nonce)
                    .with_balance(U256::from(100)),
            );
        }

        for (from, value, sender, nonce) in [
            (None, Some("0x7".to_owned()), alice, 3),
            (Some(bob.to_string()), None, bob, 9),
            (None, None, alice, 4),
            (Some(bob.to_string()), Some("0xb".to_owned()), bob, 10),
        ] {
            let call = decode_call(
                (target.to_string(), "0x".into(), from, value),
                alice,
                Some(TEST_GAS_LIMIT),
            )
            .unwrap();
            let tx = build_batch_tx(&mut db, call, ETHEREUM_MAINNET_CHAIN_ID).unwrap();
            assert_eq!((tx.caller, tx.nonce), (sender, nonce));
            let mut evm = Context::mainnet()
                .with_db(&mut db)
                .modify_cfg_chained(|cfg| {
                    configure_fork_cfg(cfg, SpecId::CANCUN, ETHEREUM_MAINNET_CHAIN_ID, false)
                })
                .build_mainnet();
            assert!(evm.transact_commit(tx).unwrap().is_success());
        }
        for (addr, expected) in [(alice, 93), (bob, 89), (target, 18)] {
            assert_eq!(
                db.basic(addr).unwrap().unwrap().balance,
                U256::from(expected)
            );
        }
    }

    #[test]
    fn build_tx_preserves_explicit_nonce() {
        let params = CallParams {
            to: Address::repeat_byte(TEST_TO_BYTE),
            data: Vec::new(),
            from: Address::repeat_byte(TEST_FROM_BYTE),
            value: U256::ZERO,
            gas_limit: None,
        };

        let tx = build_tx_with_nonce(
            &params,
            Bytes::new(),
            OPTIMISM_MAINNET_CHAIN_ID,
            Some(TEST_NONCE),
        )
        .expect("valid tx");

        assert_eq!(tx.nonce, TEST_NONCE);
        assert_eq!(tx.chain_id, Some(OPTIMISM_MAINNET_CHAIN_ID));
    }

    #[test]
    fn spec_id_follows_mainnet_hardfork_boundaries() {
        let cases = [
            (0, SpecId::FRONTIER),
            (1, SpecId::FRONTIER),
            (1_149_999, SpecId::FRONTIER),
            (1_150_000, SpecId::HOMESTEAD),
            (2_462_999, SpecId::HOMESTEAD),
            (2_463_000, SpecId::TANGERINE),
            (2_674_999, SpecId::TANGERINE),
            (2_675_000, SpecId::SPURIOUS_DRAGON),
            (4_369_999, SpecId::SPURIOUS_DRAGON),
            (4_370_000, SpecId::BYZANTIUM),
            (7_279_999, SpecId::BYZANTIUM),
            (7_280_000, SpecId::PETERSBURG),
            (9_068_999, SpecId::PETERSBURG),
            (9_069_000, SpecId::ISTANBUL),
            (12_243_999, SpecId::ISTANBUL),
            (12_244_000, SpecId::BERLIN),
            (12_964_999, SpecId::BERLIN),
            (12_965_000, SpecId::LONDON),
            (15_537_393, SpecId::LONDON),
            (15_537_394, SpecId::MERGE),
            (17_034_869, SpecId::MERGE),
            (17_034_870, SpecId::SHANGHAI),
            (19_426_586, SpecId::SHANGHAI),
            (19_426_587, SpecId::CANCUN),
            (22_431_083, SpecId::CANCUN),
            (22_431_084, SpecId::PRAGUE),
            (23_935_693, SpecId::PRAGUE),
            (23_935_694, SpecId::OSAKA),
            (u64::MAX, SpecId::OSAKA),
        ];

        for (block, spec) in cases {
            assert_eq!(
                spec_id_for_fork(ETHEREUM_MAINNET_CHAIN_ID, block, 0).unwrap(),
                spec,
                "block {block}"
            );
        }
    }

    #[test]
    fn spec_id_rejects_unknown_chain() {
        match spec_id_for_fork(11_155_111, 19_426_587, 0) {
            Err(EvmError::ForkError(msg)) => {
                assert!(msg.contains("11155111"), "{msg}");
                assert!(msg.contains("spec_id"), "{msg}");
            }
            other => panic!("expected ForkError, got {other:?}"),
        }
    }

    #[test]
    fn spec_id_follows_base_hardfork_timestamps() {
        let cases = [
            (0, SpecId::MERGE),
            (1_704_992_400, SpecId::MERGE),
            (1_704_992_401, SpecId::SHANGHAI),
            (1_710_374_400, SpecId::SHANGHAI),
            (1_710_374_401, SpecId::CANCUN),
            (1_746_806_400, SpecId::CANCUN),
            (1_746_806_401, SpecId::PRAGUE),
            (1_779_991_199, SpecId::PRAGUE),
            (1_779_991_200, SpecId::OSAKA),
            (u64::MAX, SpecId::OSAKA),
        ];

        for (timestamp, spec) in cases {
            assert_eq!(
                spec_id_for_fork(BASE_MAINNET_CHAIN_ID, 15_000_000, timestamp).unwrap(),
                spec,
                "base timestamp {timestamp}"
            );
        }
    }

    #[test]
    fn spec_id_follows_op_hardfork_timestamps() {
        let cases = [
            (0, SpecId::MERGE),
            (1_704_992_401, SpecId::SHANGHAI),
            (1_710_374_401, SpecId::CANCUN),
            (1_746_806_401, SpecId::PRAGUE),
            (1_783_526_400, SpecId::PRAGUE),
            (1_783_526_401, SpecId::OSAKA),
        ];

        for (timestamp, spec) in cases {
            assert_eq!(
                spec_id_for_fork(OPTIMISM_MAINNET_CHAIN_ID, 120_000_000, timestamp).unwrap(),
                spec,
                "op timestamp {timestamp}"
            );
        }
    }

    #[test]
    fn spec_id_does_not_apply_mainnet_block_schedule_to_base() {
        // Base block 15_000_000 is post-Ecotone (Cancun) on the L2 timestamp
        // schedule. The same block number on Ethereum mainnet is still London.
        let timestamp = 1_710_374_401;
        assert_eq!(
            spec_id_for_fork(BASE_MAINNET_CHAIN_ID, 15_000_000, timestamp).unwrap(),
            SpecId::CANCUN
        );
        assert_eq!(
            spec_id_for_fork(ETHEREUM_MAINNET_CHAIN_ID, 15_000_000, timestamp).unwrap(),
            SpecId::LONDON
        );
    }

    #[test]
    fn caller_spec_id_overrides_schedule_and_unknown_chain() {
        assert_eq!(
            resolve_fork_spec_id(Some("Cancun"), 42_161, 1, 1).unwrap(),
            SpecId::CANCUN
        );
        assert_eq!(
            resolve_fork_spec_id(Some("Shanghai"), ETHEREUM_MAINNET_CHAIN_ID, 0, 0).unwrap(),
            SpecId::SHANGHAI
        );
        match resolve_fork_spec_id(None, 42_161, 1, 1) {
            Err(EvmError::ForkError(msg)) => assert!(msg.contains("42161"), "{msg}"),
            other => panic!("expected ForkError, got {other:?}"),
        }
    }

    #[test]
    fn unknown_caller_spec_id_fails_without_falling_back() {
        match parse_caller_spec_id("cancun") {
            Err(EvmError::ForkError(msg)) => {
                assert!(msg.contains("cancun"), "{msg}");
                assert!(msg.contains("unknown spec_id"), "{msg}");
            }
            other => panic!("expected ForkError, got {other:?}"),
        }
        match parse_caller_spec_id("Latest") {
            Err(EvmError::ForkError(msg)) => assert!(msg.contains("Latest"), "{msg}"),
            other => panic!("expected ForkError, got {other:?}"),
        }
        assert_eq!(parse_caller_spec_id("Osaka").unwrap(), SpecId::OSAKA);
        assert_eq!(
            parse_caller_spec_id("Spurious").unwrap(),
            SpecId::SPURIOUS_DRAGON
        );
    }

    fn execute_code_under_spec(
        spec: SpecId,
        chain_id: u64,
        code: Vec<u8>,
    ) -> Result<TxResult, EvmError> {
        use revm::state::AccountInfo;
        use revm_database::EmptyDB;

        let to = Address::repeat_byte(TEST_TO_BYTE);
        let from = Address::repeat_byte(TEST_FROM_BYTE);
        let mut db = CacheDB::new(EmptyDB::default());
        db.insert_account_info(
            to,
            AccountInfo::default().with_code(Bytecode::new_raw(Bytes::from(code))),
        );
        db.insert_account_info(
            from,
            AccountInfo::default().with_balance(U256::from(1_000_000_000_000_000u64)),
        );

        let params = CallParams {
            to,
            from,
            data: Vec::new(),
            value: U256::ZERO,
            gas_limit: Some(TEST_GAS_LIMIT),
        };
        let tx = build_tx(&params, Bytes::new(), chain_id).expect("valid tx");

        let mut evm = Context::mainnet()
            .with_db(&mut db)
            .modify_cfg_chained(|cfg| configure_fork_cfg(cfg, spec, chain_id, true))
            .build_mainnet();

        let result = evm.transact(tx).map_err(classify_transport_error)?;
        extract_tx_result(result.result)
    }

    const SELFDESTRUCT_BENEFICIARY_BYTE: u8 = 0xbe;
    const SELFDESTRUCT_BALANCE: u64 = 1_000;
    const SELFDESTRUCT_SLOT_VALUE: u64 = 7;

    // PUSH20 <beneficiary>; SELFDESTRUCT
    fn selfdestruct_to(beneficiary: Address) -> Vec<u8> {
        [&[0x73][..], beneficiary.as_slice(), &[0xff]].concat()
    }

    // One committed call through the `do_simulate_batch` path, then the
    // finalized state is read back from the cache.
    fn commit_call(
        db: &mut CacheDB<revm_database::EmptyDB>,
        spec: SpecId,
        to: Address,
    ) -> TxResult {
        let from = Address::repeat_byte(TEST_FROM_BYTE);
        db.insert_account_info(
            from,
            revm::state::AccountInfo::default().with_balance(U256::from(1_000_000_000_000_000u64)),
        );
        let params = CallParams {
            to,
            from,
            data: Vec::new(),
            value: U256::ZERO,
            gas_limit: Some(200_000),
        };
        let tx = build_tx_with_nonce(&params, Bytes::new(), ETHEREUM_MAINNET_CHAIN_ID, Some(0))
            .expect("valid tx");
        let mut evm = Context::mainnet()
            .with_db(db)
            .modify_cfg_chained(|cfg| {
                configure_fork_cfg(cfg, spec, ETHEREUM_MAINNET_CHAIN_ID, false)
            })
            .build_mainnet();
        let result = evm.transact_commit(tx).expect("transact_commit");
        extract_tx_result(result).expect("tx result")
    }

    fn predeployed_selfdestruct(
        spec: SpecId,
    ) -> (CacheDB<revm_database::EmptyDB>, Address, Bytecode) {
        let victim = Address::repeat_byte(TEST_TO_BYTE);
        let beneficiary = Address::repeat_byte(SELFDESTRUCT_BENEFICIARY_BYTE);
        let code = Bytecode::new_raw(Bytes::from(selfdestruct_to(beneficiary)));
        let mut db = CacheDB::new(revm_database::EmptyDB::default());
        db.insert_account_info(
            victim,
            revm::state::AccountInfo::default()
                .with_balance(U256::from(SELFDESTRUCT_BALANCE))
                .with_code(code.clone()),
        );
        db.insert_account_storage(victim, U256::ZERO, U256::from(SELFDESTRUCT_SLOT_VALUE))
            .expect("seed storage");
        let result = commit_call(&mut db, spec, victim);
        assert!(result.success, "{result:?}");
        (db, victim, code)
    }

    fn balance_of(db: &CacheDB<revm_database::EmptyDB>, address: Address) -> U256 {
        db.basic_ref(address)
            .expect("basic_ref")
            .map(|info| info.balance)
            .unwrap_or_default()
    }

    #[test]
    fn cancun_selfdestruct_of_existing_contract_moves_balance_and_keeps_code_and_storage() {
        // EIP-6780: outside its creating transaction SELFDESTRUCT only sends the balance.
        let (db, victim, code) = predeployed_selfdestruct(SpecId::CANCUN);
        let beneficiary = Address::repeat_byte(SELFDESTRUCT_BENEFICIARY_BYTE);

        let info = db
            .basic_ref(victim)
            .expect("basic_ref")
            .expect("account survives");
        assert_eq!(info.balance, U256::ZERO);
        assert_eq!(info.code_hash, code.hash_slow());
        assert_eq!(
            db.code_by_hash_ref(info.code_hash)
                .expect("code")
                .original_bytes(),
            code.original_bytes()
        );
        assert_eq!(
            db.storage_ref(victim, U256::ZERO).expect("storage"),
            U256::from(SELFDESTRUCT_SLOT_VALUE)
        );
        assert_eq!(
            balance_of(&db, beneficiary),
            U256::from(SELFDESTRUCT_BALANCE)
        );
    }

    #[test]
    fn pre_cancun_selfdestruct_of_existing_contract_destroys_it() {
        // Control: the Cancun assertions above must distinguish the old semantics.
        let (db, victim, _code) = predeployed_selfdestruct(SpecId::SHANGHAI);
        let beneficiary = Address::repeat_byte(SELFDESTRUCT_BENEFICIARY_BYTE);

        assert_eq!(db.basic_ref(victim).expect("basic_ref"), None);
        assert_eq!(
            db.storage_ref(victim, U256::ZERO).expect("storage"),
            U256::ZERO
        );
        assert_eq!(
            balance_of(&db, beneficiary),
            U256::from(SELFDESTRUCT_BALANCE)
        );
    }

    #[test]
    fn cancun_selfdestruct_in_creating_transaction_destroys_the_new_account() {
        let factory = Address::repeat_byte(TEST_TO_BYTE);
        let beneficiary = Address::repeat_byte(SELFDESTRUCT_BENEFICIARY_BYTE);
        // Initcode: SSTORE(0, 7); PUSH20 <beneficiary>; SELFDESTRUCT
        let initcode = [
            &[0x60, 0x07, 0x60, 0x00, 0x55][..],
            &selfdestruct_to(beneficiary),
        ]
        .concat();
        let len = u8::try_from(initcode.len()).expect("short initcode");
        // CODECOPY(0, 0x15, len); CREATE(SELFBALANCE, 0, len); MSTORE(0, addr); RETURN(0, 32)
        let prefix = [
            0x60, len, 0x60, 0x15, 0x60, 0x00, 0x39, 0x60, len, 0x60, 0x00, 0x47, 0xf0, 0x60, 0x00,
            0x52, 0x60, 0x20, 0x60, 0x00, 0xf3,
        ];
        assert_eq!(prefix.len(), 0x15);
        let mut db = CacheDB::new(revm_database::EmptyDB::default());
        db.insert_account_info(
            factory,
            revm::state::AccountInfo::default()
                .with_nonce(1)
                .with_balance(U256::from(SELFDESTRUCT_BALANCE))
                .with_code(Bytecode::new_raw(Bytes::from(
                    [&prefix[..], &initcode].concat(),
                ))),
        );

        let result = commit_call(&mut db, SpecId::CANCUN, factory);
        let created = factory.create(1);

        assert!(result.success, "{result:?}");
        assert_eq!(result.output, bytes_to_hex(created.into_word().as_slice()));
        assert_eq!(db.basic_ref(created).expect("basic_ref"), None);
        assert_eq!(
            db.storage_ref(created, U256::ZERO).expect("storage"),
            U256::ZERO
        );
        assert_eq!(balance_of(&db, factory), U256::ZERO);
        assert_eq!(
            balance_of(&db, beneficiary),
            U256::from(SELFDESTRUCT_BALANCE)
        );
    }

    #[test]
    fn chainid_opcode_uses_fork_chain_even_with_a_caller_spec_override() {
        // CHAINID; MSTORE(0); RETURN(0, 32), EIP-1344.
        let code = hex::decode("4660005260206000f3").expect("chainid runtime");
        // Arbitrum has no schedule: the override must change only the revision.
        const ARBITRUM_MAINNET_CHAIN_ID: u64 = 42_161;
        for chain_id in [
            ETHEREUM_MAINNET_CHAIN_ID,
            OPTIMISM_MAINNET_CHAIN_ID,
            BASE_MAINNET_CHAIN_ID,
            ARBITRUM_MAINNET_CHAIN_ID,
        ] {
            let spec = resolve_fork_spec_id(Some("Cancun"), chain_id, 0, 0).unwrap();
            let result =
                execute_code_under_spec(spec, chain_id, code.clone()).expect("CHAINID execution");
            assert!(result.success);
            assert_eq!(result.output, format!("0x{chain_id:064x}"));
        }
    }

    #[test]
    fn tload_differs_between_base_and_mainnet_at_same_block_number() {
        // TLOAD (0x5c, EIP-1153): halt before Cancun, zero-word return after.
        // Same bytecode as the Elixir Cancun-boundary integration test.
        let tload = hex::decode("60005c60005260206000f3").expect("tload runtime");
        let timestamp = 1_710_374_401;
        let base_spec = spec_id_for_fork(BASE_MAINNET_CHAIN_ID, 15_000_000, timestamp).unwrap();
        let mainnet_spec =
            spec_id_for_fork(ETHEREUM_MAINNET_CHAIN_ID, 15_000_000, timestamp).unwrap();
        assert_eq!(base_spec, SpecId::CANCUN);
        assert_eq!(mainnet_spec, SpecId::LONDON);

        let on_base = execute_code_under_spec(base_spec, BASE_MAINNET_CHAIN_ID, tload.clone())
            .expect("cancun tload");
        assert!(on_base.success);
        assert_eq!(
            on_base.output,
            "0x0000000000000000000000000000000000000000000000000000000000000000"
        );

        match execute_code_under_spec(mainnet_spec, ETHEREUM_MAINNET_CHAIN_ID, tload) {
            Err(EvmError::ExecutionError(msg)) => {
                assert!(msg.contains("halt"), "{msg}");
                assert!(
                    msg.contains("NotActivated") || msg.contains("OpcodeNotFound"),
                    "{msg}"
                );
            }
            other => panic!("expected TLOAD halt under London, got {other:?}"),
        }
    }

    #[derive(Debug)]
    struct WrappedError<E> {
        message: &'static str,
        source: E,
    }

    impl<E: std::fmt::Display> std::fmt::Display for WrappedError<E> {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.write_str(self.message)
        }
    }

    impl<E: std::error::Error + 'static> std::error::Error for WrappedError<E> {
        fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
            Some(&self.source)
        }
    }

    #[derive(Debug)]
    struct DisplayError(&'static str);

    impl std::fmt::Display for DisplayError {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.write_str(self.0)
        }
    }

    impl std::error::Error for DisplayError {}

    fn block_on<F: std::future::Future>(fut: F) -> F::Output {
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("tokio runtime")
            .block_on(fut)
    }

    fn wrap_reqwest(err: reqwest::Error) -> WrappedError<reqwest::Error> {
        WrappedError {
            message: "database error",
            source: err,
        }
    }

    fn reqwest_timeout_error() -> reqwest::Error {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind");
        let addr = listener.local_addr().expect("addr");
        let err = block_on(async move {
            let client = reqwest::Client::builder()
                .timeout(Duration::from_millis(80))
                .build()
                .expect("client");
            client
                .get(format!("http://{addr}/"))
                .send()
                .await
                .expect_err("listener never accepts HTTP")
        });
        drop(listener);
        assert!(
            err.is_timeout(),
            "timeout fixture is not a timeout: {err:?} timeout={} connect={}",
            err.is_timeout(),
            err.is_connect()
        );
        err
    }

    fn reqwest_connect_error() -> reqwest::Error {
        let err = block_on(async {
            let client = reqwest::Client::builder()
                .unix_socket("/no/such/onchain_evm/connect.sock")
                .build()
                .expect("client");
            client
                .get("http://localhost/")
                .send()
                .await
                .expect_err("unix socket path does not exist")
        });
        assert!(
            err.is_connect(),
            "connect fixture is not a connect failure: {err:?} timeout={} connect={}",
            err.is_timeout(),
            err.is_connect()
        );
        err
    }

    fn assert_timeout(err: EvmError) {
        match err {
            EvmError::Timeout(_) => {}
            other => panic!("expected Timeout, got {other:?}"),
        }
    }

    fn assert_fork_error(err: EvmError) {
        match err {
            EvmError::ForkError(_) => {}
            other => panic!("expected ForkError, got {other:?}"),
        }
    }

    fn assert_execution_error(err: EvmError) {
        match err {
            EvmError::ExecutionError(_) => {}
            other => panic!("expected ExecutionError, got {other:?}"),
        }
    }

    #[test]
    fn fork_guard_discards_panic_payload() {
        let result = guard_fork::<()>(|| panic!("secret"));
        assert!(matches!(result, Err(EvmError::ForkError(msg)) if msg == "fork RPC panicked"));
    }

    #[test]
    fn error_chain_redacts_urls_in_wrappers_and_sources() {
        let err = WrappedError {
            message: "RPC (https://user:password@example.org/path?token=key#fragment) failed",
            source: DisplayError("redirect to HTTP://example.org/secret"),
        };
        assert_eq!(
            error_chain_string(&err),
            "RPC [redacted URL] failed: redirect to [redacted URL]"
        );
    }

    #[test]
    fn error_chain_redacts_escaped_and_percent_encoded_urls() {
        for url in [
            r"https:\/\/user:pass@example.org/key?token=secret",
            r"http:\/\/example.org/key",
            r"wss:\/\/example.org/key",
            r"ws:\/\/example.org/key",
            "https%3A%2F%2Fexample.org%2Fkey",
            "http%3a%2f%2fexample.org%2Fkey",
            "wss%3a%2F%2fexample.org%2Fkey",
            "ws%3A%2f%2Fexample.org%2Fkey",
        ] {
            assert_eq!(error_chain_string(&DisplayError(url)), "[redacted URL]");
        }
    }

    #[test]
    fn alloy_fork_timeout_preserves_classification_without_credentials() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let url = format!("http://private-user:private-pass@{addr}/private-path?private-key=private-value#private-fragment");
        match build_fork(&url, BlockId::latest(), 100, 500, None) {
            Err(EvmError::Timeout(msg)) => {
                assert!(!msg.is_empty());
                assert!(!msg.contains("private-"), "{msg}");
            }
            Err(other) => panic!("expected timeout, got {other:?}"),
            Ok(_) => panic!("listener never responds"),
        }
    }

    #[test]
    fn classify_transport_error_timeout_via_source_chain() {
        assert_timeout(classify_transport_error(wrap_reqwest(
            reqwest_timeout_error(),
        )));
    }

    #[test]
    fn classify_transport_error_connect_via_source_chain() {
        assert_fork_error(classify_transport_error(wrap_reqwest(
            reqwest_connect_error(),
        )));
    }

    #[test]
    fn classify_transport_error_timeout_via_display_fallback() {
        assert_timeout(classify_transport_error(DisplayError(
            "operation timed out",
        )));
        assert_timeout(classify_transport_error(DisplayError("deadline exceeded")));
        assert_timeout(classify_transport_error(DisplayError("request timed out")));
    }

    #[test]
    fn classify_transport_error_fork_error_via_display_fallback() {
        assert_fork_error(classify_transport_error(DisplayError(
            "error sending request for url (http://127.0.0.1/)",
        )));
        assert_fork_error(classify_transport_error(DisplayError("connection refused")));
        assert_fork_error(classify_transport_error(DisplayError(
            "dns error: failed to lookup",
        )));
    }

    #[test]
    fn classify_transport_error_unmatched_display_is_execution_error() {
        assert_execution_error(classify_transport_error(DisplayError("halt: OutOfGas")));
    }

    #[test]
    fn parse_block_id_numeric_blocks() {
        assert_eq!(parse_block_id(Some(0), None).unwrap(), BlockId::number(0));
        assert_eq!(
            parse_block_id(Some(19_426_587), None).unwrap(),
            BlockId::number(19_426_587)
        );
        assert_eq!(
            parse_block_id(Some(7), Some("pending")).unwrap(),
            BlockId::number(7),
            "numeric block wins over a tag"
        );
    }

    #[test]
    fn parse_block_id_supported_tags() {
        let tags = [
            ("latest", BlockId::latest()),
            ("finalized", BlockId::finalized()),
            ("safe", BlockId::safe()),
            ("pending", BlockId::pending()),
            ("earliest", BlockId::earliest()),
        ];
        for (tag, expected) in tags {
            assert_eq!(
                parse_block_id(None, Some(tag)).unwrap(),
                expected,
                "tag {tag}"
            );
        }
        assert_eq!(
            parse_block_id(None, None).unwrap(),
            BlockId::latest(),
            "missing tag defaults to latest"
        );
    }

    #[test]
    fn parse_block_id_unknown_tag() {
        match parse_block_id(None, Some("canonical")) {
            Err(EvmError::ExecutionError(msg)) => {
                assert!(msg.contains("unknown block tag"), "{msg}");
                assert!(msg.contains("canonical"), "{msg}");
            }
            other => panic!("expected ExecutionError, got {other:?}"),
        }
    }

    #[test]
    fn encode_error_maps_all_variants_to_atom_tags() {
        assert_eq!(
            encode_error_tag(&EvmError::Revert("revert".into())),
            "evm_revert"
        );
        assert_eq!(
            encode_error_tag(&EvmError::ExecutionError("halt".into())),
            "evm_error"
        );
        assert_eq!(
            encode_error_tag(&EvmError::ForkError("refused".into())),
            "fork_error"
        );
        assert_eq!(
            encode_error_tag(&EvmError::Timeout("deadline".into())),
            "timeout"
        );
    }

    #[test]
    fn apply_state_overrides_merges_fields_on_unfetched_account() {
        use revm::state::AccountInfo;
        use revm_database::EmptyDB;

        let addr = Address::repeat_byte(0x42);
        let existing_code = Bytes::from(vec![0x00]);
        let existing = AccountInfo {
            balance: U256::from(1),
            nonce: 9,
            code: Some(Bytecode::new_raw(existing_code.clone())),
            ..Default::default()
        };

        let mut fork = CacheDB::new(EmptyDB::default());
        fork.insert_account_info(addr, existing);

        let mut db = CacheDB::new(fork);
        let mut fields = HashMap::new();
        fields.insert("balance".to_string(), "0x63".to_string());
        let mut overrides = HashMap::new();
        overrides.insert(bytes_to_hex(addr.as_slice()), fields);

        apply_state_overrides_map(&mut db, &overrides).expect("override");

        let info = db.basic(addr).expect("basic").expect("account exists");
        assert_eq!(info.balance, U256::from(0x63));
        assert_eq!(
            info.nonce, 9,
            "nonce from the unfetched fork account must survive a balance-only override"
        );
        assert_eq!(info.code, Some(Bytecode::new_raw(existing_code)));
    }
}
