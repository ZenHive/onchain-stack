use super::{
    atoms, check_depth, ColorChoice, FileName, Lexer, Session, MAX_AST_DEPTH, MAX_SOURCE_BYTES,
};
use rustler::{Encoder, Env, Term};
use solar::{
    ast::{self, Visit},
    codegen::{generate_contract_bytecodes, ContractSelection},
    config::{version::SEMVER_VERSION, CompileOpts},
    interface::{
        diagnostics::{DiagCtxt, InMemoryEmitter, JsonEmitter},
        Span,
    },
    sema::{Compiler, CompilerRef},
};
use std::ops::ControlFlow;

// Solar can parse long postfix and binary chains iteratively. Bound the combined
// depth of recursive nodes before lowering walks them on the dirty scheduler.
struct AstDepth(usize);

impl AstDepth {
    fn descend(&self, span: Span) -> ControlFlow<Span, Self> {
        if self.0 >= MAX_AST_DEPTH {
            ControlFlow::Break(span)
        } else {
            ControlFlow::Continue(Self(self.0 + 1))
        }
    }
}

impl<'ast> Visit<'ast> for AstDepth {
    type BreakValue = Span;

    fn visit_expr(&mut self, expr: &'ast ast::Expr<'ast>) -> ControlFlow<Span> {
        self.descend(expr.span)?.walk_expr(expr)
    }

    fn visit_stmt(&mut self, stmt: &'ast ast::Stmt<'ast>) -> ControlFlow<Span> {
        self.descend(stmt.span)?.walk_stmt(stmt)
    }

    fn visit_ty(&mut self, ty: &'ast ast::Type<'ast>) -> ControlFlow<Span> {
        self.descend(ty.span)?.walk_ty(ty)
    }

    fn visit_yul_expr(&mut self, expr: &'ast ast::yul::Expr<'ast>) -> ControlFlow<Span> {
        self.descend(expr.span)?.walk_yul_expr(expr)
    }

    fn visit_yul_stmt(&mut self, stmt: &'ast ast::yul::Stmt<'ast>) -> ControlFlow<Span> {
        self.descend(stmt.span)?.walk_yul_stmt(stmt)
    }
}

#[rustler::nif(schedule = "DirtyCpu")]
fn compile_native<'a>(
    env: Env<'a>,
    source: &str,
    root: Option<&str>,
    evm: Option<&str>,
    optimizer: Option<&str>,
    runs: Option<u64>,
) -> Term<'a> {
    let result = std::panic::catch_unwind(|| compile(source, root, evm, optimizer, runs))
        .unwrap_or_else(|_| Err("Solar compiler failed".into()));
    match result {
        Ok(output) => (atoms::ok(), output).encode(env),
        Err(reason) => (atoms::error(), reason).encode(env),
    }
}

fn compile(
    source: &str,
    root: Option<&str>,
    evm: Option<&str>,
    optimizer: Option<&str>,
    runs: Option<u64>,
) -> Result<String, String> {
    if source.len() > MAX_SOURCE_BYTES {
        return Err(format!("Solidity source exceeds {MAX_SOURCE_BYTES} bytes"));
    }
    let mut opts = CompileOpts {
        optimizer_runs: runs,
        ..Default::default()
    };
    if let Some(version) = evm {
        opts.evm_version = version.parse().map_err(|_| "Invalid EVM version")?;
    }
    if let Some(mode) = optimizer {
        opts.optimization = mode.parse().map_err(|_| "Invalid optimizer mode")?;
    }
    let (emitter, diagnostics) = InMemoryEmitter::new();
    let sess = Session::builder()
        .opts(opts)
        .dcx(DiagCtxt::new(Box::new(emitter)))
        .single_threaded()
        .build();
    let mut compiler = Compiler::new(sess);
    let artifact = compiler.enter_mut(|c| generate(c, source, root));
    let sess = compiler.sess();
    let mut json = JsonEmitter::new(
        Box::new(std::io::sink()),
        sess.clone_source_map(),
        ColorChoice::Never,
    );
    let diagnostics = diagnostics.read();
    let messages: Vec<_> = diagnostics
        .iter()
        .map(|d| json.solc_diagnostic(d))
        .collect();
    let output = match artifact {
        Ok((abi, deployment, runtime)) => serde_json::json!({
            "abi": abi, "bytecode": deployment, "runtime_bytecode": runtime,
            "warnings": messages, "compiler_version": SEMVER_VERSION,
            "evm_version": sess.opts.evm_version.to_string(),
            "optimizer": sess.opts.optimization.to_string(), "optimizer_runs": sess.opts.optimizer_runs
        }),
        Err(_) => serde_json::json!({"errors": messages}),
    };
    Ok(output.to_string())
}

fn generate(
    c: &mut CompilerRef<'_>,
    source: &str,
    root: Option<&str>,
) -> solar::interface::Result<(serde_json::Value, String, String)> {
    let sess = c.sess();
    let dcx = &sess.dcx;
    let file = sess
        .source_map()
        .new_source_file(FileName::Custom("input.sol".into()), source)
        .map_err(|_| dcx.err("Cannot load Solidity source").emit())?;
    check_depth(sess, &Lexer::from_source_file(sess, &file).into_tokens())?;
    dcx.has_errors()?;
    let mut parser = c.parse();
    parser.set_resolve_imports(false);
    parser.add_file(file);
    parser.parse();
    dcx.has_errors()?;
    for unit in c.sources().asts() {
        for item in unit.items.iter() {
            if matches!(item.kind, ast::ItemKind::Import(_)) {
                return Err(dcx.emit_err(item.span, "Compilation requires a self-contained source"));
            }
        }
        if let ControlFlow::Break(span) = AstDepth(0).visit_source_unit(unit) {
            return Err(dcx.emit_err(span, "AST depth limit exceeded"));
        }
    }
    let _ = c.lower_asts()?;
    let _ = c.analysis()?;
    dcx.has_errors()?;
    let gcx = c.gcx();
    let mut contracts = ContractSelection::All
        .into_iter(gcx)
        .filter(|&id| root.is_none_or(|name| gcx.hir.contract(id).name.as_str() == name));
    let id = contracts
        .next()
        .ok_or_else(|| dcx.err("No matching deployable contract").emit())?;
    if contracts.next().is_some() {
        return Err(dcx
            .err("Multiple deployable contracts, specify root_contract")
            .emit());
    }
    let empty = ContractSelection::empty(gcx);
    let mut selected = empty.clone();
    selected.insert(id);
    let artifacts = generate_contract_bytecodes(gcx, &selected, &empty, &empty, None, &empty)?;
    dcx.has_errors()?;
    let artifact = artifacts
        .get(&id)
        .ok_or_else(|| dcx.err("Missing contract artifact").emit())?;
    if !artifact.deployment_link_references.is_empty()
        || !artifact.runtime_link_references.is_empty()
    {
        return Err(dcx.err("Unresolved library addresses").emit());
    }
    let abi = serde_json::to_value(gcx.contract_abi(id))
        .map_err(|_| dcx.err("Cannot encode ABI").emit())?;
    Ok((
        abi,
        artifact.deployment.to_string(),
        artifact.runtime.to_string(),
    ))
}

#[test]
fn solar_emits_abi_and_both_bytecodes() {
    let sum = "1+".repeat(41);
    let source = format!(
        "contract Probe {{ function value() external pure returns(uint) {{ return {sum}1; }} }}"
    );
    let output = compile(&source, None, None, None, None).unwrap();
    let result: serde_json::Value = serde_json::from_str(&output).unwrap();
    assert_eq!(result["abi"][0]["name"], "value", "{output}");
    for key in ["bytecode", "runtime_bytecode"] {
        let bytes = hex::decode(result[key].as_str().unwrap().strip_prefix("0x").unwrap()).unwrap();
        assert!(!bytes.is_empty());
    }
    assert_ne!(result["bytecode"], result["runtime_bytecode"]);
}

#[test]
fn bounded_ast_walk_rejects_deep_chains_before_lowering() {
    for body in [
        format!("return 1{};", "+1".repeat(999)),
        format!("return a{};", ".b".repeat(999)),
        format!("return f{};", "()".repeat(999)),
        format!("return a{};", "[0]".repeat(999)),
        format!("uint x; {}1;", "x = ".repeat(80)),
        format!("return {}1;", "~".repeat(80)),
        format!("{}return 1;", "if (true) ".repeat(80)),
        format!("uint{} memory x;", "[]".repeat(80)),
        format!(
            "assembly {{ let x := {}1{} }}",
            "not(".repeat(80),
            ")".repeat(80)
        ),
        format!(
            "assembly {{ {}let x := 1{} }}",
            "{".repeat(80),
            "}".repeat(80)
        ),
        format!("{}return 1{};", "if (true) ".repeat(40), "+1".repeat(40)),
    ] {
        let source =
            format!("contract C {{ function f() external pure returns (uint) {{ {body} }} }}");
        let output = compile(&source, None, None, None, None).unwrap();
        let result: serde_json::Value = serde_json::from_str(&output).unwrap();
        let error = &result["errors"][0];
        assert_eq!(error["message"], "AST depth limit exceeded", "{output}");
        assert_eq!(error["severity"], "error");
        assert!(error["sourceLocation"]["start"].is_number());
    }
}
