//! Declarative contribution discovery and dependency evaluation over syntax identities.
use super::*;
#[path = "queries/memo.rs"]
mod memo;
#[path = "queries/refinement.rs"]
mod refinement;
#[path = "queries/structural.rs"]
mod structural;
use crate::image::query::{Action, ActionId, Case, Expr, ExprId, MessagePart, Opcode, QueryImage};
use std::collections::BTreeSet;
use std::{cell::RefCell, rc::Rc};

const MODULE: &str = "core/query";

/// Register only generic query primitives. Reference/type policy remains authored YL.
pub fn register(registry: &mut OperationRegistry) -> Result<(), String> {
    struct Primitive;
    impl NativeOperation for Primitive {}
    for (name, parameters) in [
        ("get", vec!["key"]),
        ("getEarlier", vec!["key"]),
        ("getAll", vec!["key"]),
        ("contribute", vec!["key", "value"]),
        ("contributeAll", vec!["key", "values"]),
        ("ancestors", vec!["value"]),
        ("children", vec!["value"]),
        ("find", vec!["values", "callback"]),
        ("map", vec!["values", "callback"]),
        ("filter", vec!["values", "callback"]),
        ("choose", vec!["condition", "then", "else"]),
        ("values", vec!["value"]),
        ("alternatives", vec!["values"]),
        ("flatten", vec!["values"]),
        ("last", vec!["value"]),
        ("tail", vec!["value"]),
        ("isList", vec!["value"]),
        ("length", vec!["value"]),
        ("hypotheticalAll", vec!["key", "assumptions"]),
        ("hypotheticalChecked", vec!["key", "assumptions"]),
        ("every", vec!["values", "callback"]),
        ("text", vec!["value"]),
        ("isPresent", vec!["value"]),
        ("equal", vec!["left", "right"]),
        ("hasMultiple", vec!["values"]),
        ("first", vec!["value"]),
        ("hypothetical", vec!["key", "assumptions"]),
        ("facts", vec!["key"]),
        ("concat", vec!["values"]),
        ("contains", vec!["values", "value"]),
        ("unique", vec!["values"]),
        ("isSubset", vec!["left", "right"]),
        ("lookup", vec!["fields", "key"]),
        ("keys", vec!["fields"]),
        ("zip", vec!["left", "right"]),
    ] {
        registry.register(
            MODULE,
            name,
            OperationSignature {
                id: format!("{MODULE}#{name}"),
                parameters: parameters
                    .into_iter()
                    .map(|name| OperationParameter {
                        name: name.into(),
                        kind: ParameterKind::Value,
                        default: None,
                    })
                    .collect(),
                provides_context: false,
                finalization_only: false,
                contribution: matches!(name, "contribute" | "contributeAll"),
            },
            || Box::new(Primitive),
        )?;
    }
    for name in ["error", "warn", "hint"] {
        registry.register(
            "core/diagnostics",
            name,
            OperationSignature {
                id: format!("core/diagnostics#{name}"),
                parameters: ["message", "target", "related"]
                    .into_iter()
                    .enumerate()
                    .map(|(index, name)| OperationParameter {
                        name: name.into(),
                        kind: ParameterKind::Value,
                        default: (index != 0).then_some(MeaningValue::Absent),
                    })
                    .collect(),
                provides_context: false,
                finalization_only: false,
                contribution: false,
            },
            || Box::new(Primitive),
        )?;
    }
    Ok(())
}

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub enum QueryKey {
    Identity(SemanticIdentity),
    Text(String),
    Symbol(String),
    Bool(bool),
    Integer(u64),
    Tuple(Vec<QueryKey>),
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct QueryEntry {
    pub key: QueryKey,
    pub value: SemanticValue,
    pub producer: usize,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct QueryDependency {
    pub producer: usize,
    pub state: String,
    pub reads: Vec<QueryKey>,
    pub waits_for: Vec<usize>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
enum Outcome {
    Pending,
    Ready(SemanticValue),
    Conflict(Vec<usize>),
}

#[derive(Clone, Debug, PartialEq)]
enum ProducerState {
    Pending,
    Absent,
    Contribution(QueryKey, SemanticValue),
    Contributions(QueryKey, Vec<SemanticValue>),
    Diagnostic(Diagnostic),
    Conflict(Vec<usize>),
    Many(Vec<ProducerState>),
}

impl ProducerState {
    fn leaves(&self) -> Vec<&Self> {
        match self {
            Self::Many(states) => states.iter().collect(),
            state => vec![state],
        }
    }
    /// Whether a branch still waits for its inputs.
    fn is_waiting(&self) -> bool {
        self.leaves()
            .iter()
            .any(|state| matches!(state, Self::Pending | Self::Conflict(_)))
    }
}

#[derive(Clone)]
enum Guard {
    If(ExprId, bool),
    Case {
        inputs: Vec<ExprId>,
        cases: Vec<Case>,
        selected: usize,
    },
}

#[derive(Clone)]
enum Effect {
    Contribution(ExprId, ExprId),
    Contributions(ExprId, ExprId),
    Diagnostic {
        severity: crate::diagnostic::Severity,
        message: Vec<MessagePart>,
        target: Option<ExprId>,
        related: Vec<ExprId>,
    },
    Observe(ExprId),
}

#[derive(Clone)]
struct Producer<'a> {
    owner: &'a Occurrence,
    effect: Effect,
    guards: Vec<Guard>,
    span: Span,
    state: ProducerState,
    footprint: Pattern,
    reads: BTreeSet<QueryKey>,
    waits: BTreeSet<usize>,
    diagnostics: Vec<Diagnostic>,
    order: (usize, usize),
    approximate: bool,
}
impl Producer<'_> {
    /// No later round changes a settled producer (`YL.Engine.evalRule_stable`).
    fn is_settled(&self) -> bool {
        !self.approximate && !self.state.is_waiting()
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum Pattern {
    Any,
    Exact(QueryKey),
    Tuple(Vec<Pattern>),
    Union(Vec<Pattern>),
    Empty,
}
impl Pattern {
    fn at_index(&self, index: usize) -> Self {
        match self {
            Self::Tuple(values) => values.get(index).cloned().unwrap_or(Self::Empty),
            Self::Exact(QueryKey::Tuple(values)) => values
                .get(index)
                .cloned()
                .map(Self::Exact)
                .unwrap_or(Self::Empty),
            Self::Union(values) => {
                Self::Union(values.iter().map(|value| value.at_index(index)).collect())
            }
            Self::Empty => Self::Empty,
            _ => Self::Any,
        }
    }
    fn matches(&self, key: &QueryKey) -> bool {
        match self {
            Self::Any => true,
            Self::Exact(value) => value == key,
            Self::Tuple(parts) => match key {
                QueryKey::Tuple(values) if values.len() == parts.len() => {
                    parts.iter().zip(values).all(|(p, v)| p.matches(v))
                }
                _ => false,
            },
            Self::Union(parts) => parts.iter().any(|part| part.matches(key)),
            Self::Empty => false,
        }
    }
    /// Every key or part of a key this settled value can still provide. An absent
    /// slot rules out the whole tuple as a key, but not its other positions.
    fn of_value(value: &SemanticValue) -> Self {
        if let SemanticValue::Tuple(items) = value {
            let parts = items.iter().map(Self::of_value).collect::<Vec<_>>();
            let keys = parts
                .iter()
                .map(|part| match part {
                    Self::Exact(key) => Some(key.clone()),
                    _ => None,
                })
                .collect::<Option<Vec<_>>>();
            return keys
                .map(|keys| Self::Exact(QueryKey::Tuple(keys)))
                .unwrap_or(Self::Tuple(parts));
        }
        match address(value, &Span::default()) {
            Ok(Some(key)) => Self::Exact(key),
            Ok(None) => Self::Empty,
            Err(_) => Self::Any,
        }
    }
    /// Whether at least one complete key matches.
    fn is_possible(&self) -> bool {
        match self {
            Self::Any | Self::Exact(_) => true,
            Self::Tuple(parts) => parts.iter().all(Self::is_possible),
            Self::Union(parts) => parts.iter().any(Self::is_possible),
            Self::Empty => false,
        }
    }
    /// Exact: true if and only if one key matches both patterns
    /// (`YL.Pat.overlaps_iff` in `proofs/`).
    fn overlaps(&self, other: &Self) -> bool {
        match (self, other) {
            (Self::Any, other) | (other, Self::Any) => other.is_possible(),
            (Self::Empty, _) | (_, Self::Empty) => false,
            (Self::Exact(key), pattern) | (pattern, Self::Exact(key)) => pattern.matches(key),
            (Self::Union(parts), other) | (other, Self::Union(parts)) => {
                parts.iter().any(|part| part.overlaps(other))
            }
            (Self::Tuple(a), Self::Tuple(b)) => {
                a.len() == b.len() && a.iter().zip(b).all(|(a, b)| a.overlaps(b))
            }
        }
    }
}

fn union(mut patterns: Vec<Pattern>) -> Pattern {
    let mut distinct = vec![];
    for pattern in patterns.drain(..) {
        match pattern {
            Pattern::Any => return Pattern::Any,
            Pattern::Empty => {}
            pattern if distinct.contains(&pattern) => {}
            pattern => distinct.push(pattern),
        }
    }
    match distinct.len() {
        0 => Pattern::Empty,
        1 => distinct.remove(0),
        _ => Pattern::Union(distinct),
    }
}

/// Whether a match can still select this case, given what is known about its
/// selectors. Unknown selectors and patterns may turn out equal or different.
fn can_select(
    cases: &[Case],
    selected: usize,
    values: &[(ExprId, Option<SemanticValue>)],
    pattern_value: impl Fn(&ExprId) -> Option<SemanticValue>,
) -> bool {
    for (index, case) in cases.iter().enumerate() {
        for alternative in &case.alternatives {
            let mut certain = alternative.len() == values.len();
            let excluded = alternative.iter().zip(values).any(|(pattern, (_, value))| {
                let Some(pattern) = pattern else {
                    return false;
                };
                match (pattern_value(pattern), value) {
                    (Some(pattern), Some(value)) => !equal_values(&pattern, value),
                    _ => {
                        certain = false;
                        false
                    }
                }
            });
            if excluded || alternative.len() != values.len() {
                continue;
            }
            if index == selected {
                return true;
            }
            if certain {
                return false;
            }
        }
    }
    false
}

/// Exact instantiated keys have a direct index. Partially known families retain
/// a residual footprint check; an opaque key never suppresses a possible writer.
#[derive(Clone, Default)]
struct CandidateIndex {
    exact: BTreeMap<QueryKey, Vec<usize>>,
    residual: Vec<usize>,
    structural: Option<structural::StructuralIndex>,
}
impl CandidateIndex {
    #[cfg(test)]
    fn new(producers: &[Producer<'_>]) -> Self {
        Self::with_partial_keys(producers, true)
    }
    fn with_partial_keys(producers: &[Producer<'_>], partial: bool) -> Self {
        let mut index = Self::default();
        for (id, producer) in producers.iter().enumerate() {
            if !matches!(
                producer.effect,
                Effect::Contribution(..) | Effect::Contributions(..)
            ) {
                continue;
            }
            match &producer.footprint {
                Pattern::Exact(key) => index.exact.entry(key.clone()).or_default().push(id),
                Pattern::Empty => {}
                _ => index.residual.push(id),
            }
        }
        if partial && !index.residual.is_empty() {
            index.structural = Some(structural::StructuralIndex::new(
                index
                    .residual
                    .iter()
                    .map(|id| (*id, producers[*id].footprint.clone())),
            ));
        }
        index
    }
    fn candidates(&self, key: &QueryKey) -> Vec<usize> {
        let mut ids = self.exact.get(key).cloned().unwrap_or_default();
        if let Some(index) = &self.structural {
            ids.extend(index.candidates(&Pattern::Exact(key.clone())));
        } else {
            ids.extend(&self.residual);
        }
        ids.sort_unstable();
        ids
    }
}

#[derive(Clone, Default, Serialize)]
struct Trace {
    reads: BTreeSet<QueryKey>,
    waits: BTreeSet<usize>,
    producers: BTreeSet<usize>,
    diagnostics: Vec<Diagnostic>,
    order: Option<(usize, usize)>,
    branch_values: Branch,
    /// The result may still change although it is no longer pending: it read
    /// `facts`, or an absent operand decided it while another one was unsettled.
    approximate: bool,
}

impl Trace {
    fn absorb(&mut self, other: &Self) {
        self.reads.extend(other.reads.iter().cloned());
        self.waits.extend(other.waits.iter().copied());
        self.producers.extend(other.producers.iter().copied());
        self.approximate |= other.approximate;
        for diagnostic in &other.diagnostics {
            if !self.diagnostics.contains(diagnostic) {
                self.diagnostics.push(diagnostic.clone());
            }
        }
    }
}

type Locals = BTreeMap<String, SemanticValue>;
/// The selection of a match branch: the member each selector expression was
/// narrowed to, or `None` while that selector is unsettled.
type Branch = Vec<(ExprId, Option<SemanticValue>)>;
type HypotheticalMemo = memo::Memo<(Outcome, Trace)>;
struct FunctionMemo {
    function: String,
    snapshot_dependent: bool,
    outcome: Outcome,
    trace: Trace,
}

struct HypotheticalGuard(Rc<RefCell<BTreeSet<String>>>, String);
impl Drop for HypotheticalGuard {
    fn drop(&mut self) {
        self.0.borrow_mut().remove(&self.1);
    }
}

struct Engine<'a> {
    image: &'a QueryImage,
    producers: Vec<Producer<'a>>,
    discovered_blocks: BTreeSet<(usize, String)>,
    block_orders: BTreeMap<(usize, String), (usize, usize)>,
    occurrences: BTreeMap<usize, &'a Occurrence>,
    parents: BTreeMap<usize, Option<usize>>,
    terminal_parents: BTreeMap<usize, usize>,
    overrides: BTreeMap<QueryKey, SemanticValue>,
    override_origins: BTreeMap<QueryKey, Span>,
    hypothetical_active: Rc<RefCell<BTreeSet<String>>>,
    hypothetical_depth: usize,
    source: &'a str,
    hypothetical_cache: Rc<RefCell<HypotheticalMemo>>,
    function_cache: RefCell<memo::Memo<FunctionMemo>>,
    lifetime_plan: crate::image::query::lifetimes::QueryPlan,
    last_readers: BTreeMap<usize, BTreeSet<String>>,
    candidate_index: Option<CandidateIndex>,
    /// Per producer, the branches its footprint was derived from.
    producer_branches: Vec<Vec<Branch>>,
    /// Per producer, the producers its footprint was derived from.
    footprint_inputs: Vec<BTreeSet<usize>>,
    structural_templates: Option<Rc<structural::StructuralIndex>>,
    producer_versions: Vec<u64>,
    observations: Vec<Option<refinement::ObservedInputs>>,
    observation_budget: std::cell::Cell<usize>,
    #[cfg(test)]
    exact_only: bool,
    #[cfg(test)]
    scheduled_skips: std::cell::Cell<usize>,
    store_free_producers: BTreeSet<usize>,
    retired_evaluations: BTreeSet<usize>,
    #[cfg(test)]
    cache_disabled: bool,
    #[cfg(test)]
    lookup_candidates: std::cell::Cell<usize>,
    function_active: RefCell<BTreeSet<String>>,
    evaluation_depth: std::cell::Cell<usize>,
    function_work: std::cell::Cell<usize>,
    function_cache_bytes: std::cell::Cell<usize>,
}

fn source_identity(source: &SourceCapture) -> Option<SemanticIdentity> {
    match source.occurrence_selection()? {
        OccurrenceSelection::One(id) => Some(SemanticIdentity::Occurrence(id)),
        OccurrenceSelection::Terminal(id) => Some(SemanticIdentity::Service {
            service: "core/syntax".into(),
            id,
        }),
        _ => None,
    }
}

fn equal_values(left: &SemanticValue, right: &SemanticValue) -> bool {
    fn normalize(value: &SemanticValue) -> SemanticValue {
        fn selection(value: OccurrenceSelection) -> SemanticValue {
            match value {
                OccurrenceSelection::One(id) => {
                    SemanticValue::Identity(SemanticIdentity::Occurrence(id))
                }
                OccurrenceSelection::Terminal(id) => {
                    SemanticValue::Identity(SemanticIdentity::Service {
                        service: "core/syntax".into(),
                        id,
                    })
                }
                OccurrenceSelection::List(items) => {
                    SemanticValue::List(items.into_iter().map(selection).collect())
                }
                OccurrenceSelection::Absent => SemanticValue::Absent,
            }
        }
        match value {
            SemanticValue::Source(source) => source
                .occurrence_selection()
                .map(selection)
                .unwrap_or_else(|| value.clone()),
            SemanticValue::Tuple(items) => {
                SemanticValue::Tuple(items.iter().map(normalize).collect())
            }
            SemanticValue::List(items) => {
                SemanticValue::List(items.iter().map(normalize).collect())
            }
            value => value.clone(),
        }
    }
    normalize(left) == normalize(right)
}

fn address(value: &SemanticValue, span: &Span) -> Result<Option<QueryKey>, Diagnostic> {
    Ok(match value {
        SemanticValue::Absent => None,
        SemanticValue::Identity(id) => Some(QueryKey::Identity(id.clone())),
        SemanticValue::Source(source) if source.value == AstValue::None => None,
        SemanticValue::Source(source) => Some(QueryKey::Identity(
            source_identity(source).ok_or_else(|| {
                Diagnostic::error(
                    "query.key",
                    "A key requires one syntax identity, not a repeated capture",
                    source.span.clone(),
                )
            })?,
        )),
        SemanticValue::Text(value) => Some(QueryKey::Text(value.clone())),
        SemanticValue::Symbol(value) => Some(QueryKey::Symbol(value.clone())),
        SemanticValue::Bool(value) => Some(QueryKey::Bool(*value)),
        SemanticValue::Integer(value) => Some(QueryKey::Integer(*value)),
        SemanticValue::Tuple(values) => {
            let mut key = vec![];
            for value in values {
                let Some(part) = address(value, span)? else {
                    return Ok(None);
                };
                key.push(part);
            }
            Some(QueryKey::Tuple(key))
        }
        _ => {
            return Err(Diagnostic::error(
                "query.key",
                "Expected an identity, scalar, or nested tuple key",
                span.clone(),
            ))
        }
    })
}

fn primitive(name: &str) -> &str {
    name.strip_prefix("core/query#")
        .or_else(|| name.strip_prefix("std/query#"))
        .unwrap_or(name)
}

const VALUE_NODE_LIMIT: usize = 16_384;
const VALUE_BYTE_LIMIT: usize = 1024 * 1024;
const DIAGNOSTIC_ANNOTATION_LIMIT: usize = 128;
const MATCH_LIMIT: usize = 4096;
/// Even a few rules may need many rounds: positive accumulation can add one fact
/// per round. Larger programs get proportionally more.
const MIN_PROPAGATION_ROUNDS: usize = 256;
const FUNCTION_ALLOCATION_LIMIT: usize = 16 * 1024 * 1024;

fn charge_function_allocation(
    used: &std::cell::Cell<usize>,
    bytes: usize,
    span: &Span,
) -> Result<(), Diagnostic> {
    let total = used.get().saturating_add(bytes);
    if total > FUNCTION_ALLOCATION_LIMIT {
        return Err(Diagnostic::error(
            "query.resource",
            "Recursive query allocation exceeds its memory budget",
            span.clone(),
        ));
    }
    used.set(total);
    Ok(())
}

/// Measure serialized string/metadata payloads without allocating their encoding.
/// The writer stops immediately once the remaining allocation budget is exceeded.
fn function_serialized_cost(
    value: &impl Serialize,
    remaining: usize,
    span: &Span,
) -> Result<usize, Diagnostic> {
    struct Counter {
        bytes: usize,
        limit: usize,
    }
    impl std::io::Write for Counter {
        fn write(&mut self, buffer: &[u8]) -> std::io::Result<usize> {
            if buffer.len() > self.limit.saturating_sub(self.bytes) {
                return Err(std::io::Error::other(
                    "Recursive query allocation exceeds its memory budget",
                ));
            }
            self.bytes += buffer.len();
            Ok(buffer.len())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }
    let mut counter = Counter {
        bytes: 0,
        limit: remaining,
    };
    serde_json::to_writer(&mut counter, value)
        .map_err(|error| Diagnostic::error("query.resource", error.to_string(), span.clone()))?;
    Ok(counter.bytes)
}

fn charge_function_value(
    used: &std::cell::Cell<usize>,
    value: &SemanticValue,
    span: &Span,
) -> Result<(), Diagnostic> {
    let (nodes, _) = value_cost(value)
        .map_err(|message| Diagnostic::error("query.resource", message, span.clone()))?;
    let bytes = function_serialized_cost(
        value,
        FUNCTION_ALLOCATION_LIMIT.saturating_sub(used.get()),
        span,
    )?;
    charge_function_allocation(
        used,
        nodes
            .saturating_mul(128)
            .saturating_add(bytes.saturating_mul(2)),
        span,
    )
}

fn charge_function_trace(
    used: &std::cell::Cell<usize>,
    trace: &Trace,
    span: &Span,
) -> Result<(), Diagnostic> {
    charge_function_allocation(
        used,
        128usize.saturating_mul(
            trace
                .reads
                .len()
                .saturating_add(trace.waits.len())
                .saturating_add(trace.producers.len()),
        ),
        span,
    )?;
    for key in &trace.reads {
        let bytes = function_serialized_cost(
            key,
            FUNCTION_ALLOCATION_LIMIT.saturating_sub(used.get()),
            span,
        )?;
        charge_function_allocation(used, bytes.saturating_mul(2), span)?;
    }
    for value in trace
        .branch_values
        .iter()
        .filter_map(|(_, value)| value.as_ref())
    {
        charge_function_value(used, value, span)?;
    }
    for diagnostic in &trace.diagnostics {
        let bytes = function_serialized_cost(
            diagnostic,
            FUNCTION_ALLOCATION_LIMIT.saturating_sub(used.get()),
            span,
        )?;
        charge_function_allocation(used, bytes.saturating_mul(2).saturating_add(128), span)?;
    }
    Ok(())
}

#[cfg(test)]
mod function_allocation_tests {
    use super::*;

    #[test]
    fn memoized_dependency_reads_share_the_function_allocation_budget() {
        let payload = "x".repeat(16 * 1024);
        let mut trace = Trace::default();
        trace
            .reads
            .extend((0..600).map(|index| QueryKey::Text(format!("{index}:{payload}"))));
        let used = std::cell::Cell::new(0);
        let error = charge_function_trace(&used, &trace, &Span::default()).unwrap_err();
        assert_eq!(error.code, "query.resource");
        assert!(used.get() <= FUNCTION_ALLOCATION_LIMIT);
    }
}

/// Bound owned compound values before another propagation round can clone them.
fn value_cost(value: &SemanticValue) -> Result<(usize, usize), &'static str> {
    enum Part<'a> {
        Value(&'a SemanticValue),
        Ast(&'a AstValue),
        Selection(&'a OccurrenceSelection),
    }
    let mut pending = vec![(Part::Value(value), 0usize)];
    let (mut nodes, mut bytes) = (0usize, 0usize);
    while let Some((part, depth)) = pending.pop() {
        nodes += 1;
        if nodes > VALUE_NODE_LIMIT || depth > 128 {
            return Err("Query value exceeds its node/depth limit");
        }
        match part {
            Part::Value(
                SemanticValue::Tuple(items)
                | SemanticValue::List(items)
                | SemanticValue::Alternatives { values: items, .. },
            ) => pending.extend(items.iter().map(|item| (Part::Value(item), depth + 1))),
            Part::Value(SemanticValue::Text(text) | SemanticValue::Symbol(text)) => {
                bytes = bytes.saturating_add(text.len())
            }
            Part::Value(SemanticValue::Deferred { key, .. }) => {
                pending.push((Part::Value(key), depth + 1))
            }
            Part::Value(SemanticValue::Source(source)) => {
                bytes = bytes.saturating_add(source.text.len());
                pending.push((Part::Ast(&source.value), depth + 1));
                if let Some(selection) = &source.selection {
                    pending.push((Part::Selection(selection), depth + 1));
                }
            }
            Part::Ast(AstValue::Node(node)) => pending.extend(
                node.fields
                    .values()
                    .map(|item| (Part::Ast(item), depth + 1)),
            ),
            Part::Ast(AstValue::List(items)) => {
                pending.extend(items.iter().map(|item| (Part::Ast(item), depth + 1)))
            }
            Part::Ast(AstValue::Text(text)) => bytes = bytes.saturating_add(text.len()),
            Part::Selection(OccurrenceSelection::List(items)) => {
                pending.extend(items.iter().map(|item| (Part::Selection(item), depth + 1)))
            }
            _ => {}
        }
        if bytes > VALUE_BYTE_LIMIT {
            return Err("Query value exceeds its one-MiB content limit");
        }
    }
    Ok((nodes, bytes))
}

fn add_value_cost(
    cost: &mut (usize, usize),
    value: &SemanticValue,
    span: &Span,
) -> Result<(), Diagnostic> {
    let next = value_cost(value)
        .map_err(|message| Diagnostic::error("query.resource", message, span.clone()))?;
    cost.0 = cost.0.saturating_add(next.0);
    cost.1 = cost.1.saturating_add(next.1);
    if cost.0 > VALUE_NODE_LIMIT || cost.1 > VALUE_BYTE_LIMIT {
        return Err(Diagnostic::error(
            "query.resource",
            "Query collection exceeds its value budget",
            span.clone(),
        ));
    }
    Ok(())
}

fn add_key_cost(cost: &mut (usize, usize), key: &QueryKey, span: &Span) -> Result<(), Diagnostic> {
    let mut pending = vec![(key, 0usize)];
    while let Some((key, depth)) = pending.pop() {
        cost.0 += 1;
        match key {
            QueryKey::Tuple(items) => pending.extend(items.iter().map(|item| (item, depth + 1))),
            QueryKey::Text(text) | QueryKey::Symbol(text) => {
                cost.1 = cost.1.saturating_add(text.len())
            }
            _ => {}
        }
        if depth > 128 || cost.0 > VALUE_NODE_LIMIT || cost.1 > VALUE_BYTE_LIMIT {
            return Err(Diagnostic::error(
                "query.resource",
                "Branch keys exceed the evaluation limit",
                span.clone(),
            ));
        }
    }
    Ok(())
}

impl<'a> Engine<'a> {
    fn display_value(&self, value: &SemanticValue) -> String {
        match value {
            SemanticValue::Source(source) => source.text.clone(),
            SemanticValue::Text(text) => text.clone(),
            SemanticValue::Symbol(text) => text.rsplit('#').next().unwrap_or(text).into(),
            SemanticValue::Alternatives { values, .. } => values
                .iter()
                .map(|value| self.display_value(value))
                .collect::<Vec<_>>()
                .join(" | "),
            SemanticValue::Bool(value) => value.to_string(),
            SemanticValue::Integer(value) => value.to_string(),
            SemanticValue::Absent => "absent".into(),
            SemanticValue::Identity(SemanticIdentity::Occurrence(id)) => self
                .occurrences
                .get(id)
                .and_then(|owner| self.source.get(owner.span.start..owner.span.end))
                .unwrap_or("")
                .into(),
            SemanticValue::Tuple(items) => format!(
                "({})",
                items
                    .iter()
                    .map(|value| self.display_value(value))
                    .collect::<Vec<_>>()
                    .join(", ")
            ),
            SemanticValue::List(items) => format!(
                "[{}]",
                items
                    .iter()
                    .map(|value| self.display_value(value))
                    .collect::<Vec<_>>()
                    .join(", ")
            ),
            value => serde_json::to_string(value).unwrap_or_else(|_| "<value>".into()),
        }
    }

    fn capture_value(&self, capture: SourceCapture) -> SemanticValue {
        fn materialize(
            engine: &Engine<'_>,
            selected: OccurrenceSelection,
            value: AstValue,
            outer: &SourceCapture,
            position: &mut usize,
        ) -> SemanticValue {
            if let OccurrenceSelection::List(items) = selected {
                let values = match value {
                    AstValue::List(items) => items,
                    _ => vec![],
                };
                return SemanticValue::List(
                    items
                        .into_iter()
                        .enumerate()
                        .map(|(index, selected)| {
                            materialize(
                                engine,
                                selected,
                                values.get(index).cloned().unwrap_or(AstValue::None),
                                outer,
                                position,
                            )
                        })
                        .collect(),
                );
            }
            if matches!(selected, OccurrenceSelection::Absent) {
                return SemanticValue::Absent;
            }
            let span = match &selected {
                OccurrenceSelection::One(id) => engine
                    .occurrences
                    .get(id)
                    .map(|owner| owner.span.clone())
                    .unwrap_or_else(|| outer.span.clone()),
                OccurrenceSelection::Terminal(_) => {
                    let span = outer
                        .element_spans
                        .get(*position)
                        .cloned()
                        .unwrap_or_else(|| outer.span.clone());
                    span
                }
                _ => outer.span.clone(),
            };
            *position += 1;
            let occurrences = match selected {
                OccurrenceSelection::One(id) => vec![id],
                _ => vec![],
            };
            SemanticValue::Source(SourceCapture {
                element_occurrences: vec![],
                element_spans: vec![],
                selection: Some(selected),
                repeated: false,
                value,
                span: span.clone(),
                text: engine.source.get(span.start..span.end).unwrap_or("").into(),
                occurrences,
            })
        }
        if capture.repeated {
            if let Some(selection) = capture.occurrence_selection() {
                return materialize(self, selection, capture.value.clone(), &capture, &mut 0);
            }
        }
        if capture.value == AstValue::None {
            SemanticValue::Absent
        } else {
            SemanticValue::Source(capture)
        }
    }

    fn new(
        language: &CompiledLanguage,
        image: &'a QueryImage,
        occurrences: &'a [Occurrence],
        source: &'a str,
        ranks: &BTreeMap<(usize, usize), usize>,
    ) -> Self {
        Self::new_with_policy(language, image, occurrences, source, ranks, true)
    }

    fn new_with_policy(
        language: &CompiledLanguage,
        image: &'a QueryImage,
        occurrences: &'a [Occurrence],
        source: &'a str,
        ranks: &BTreeMap<(usize, usize), usize>,
        cache_enabled: bool,
    ) -> Self {
        Self::new_with_partial_policy(
            language,
            image,
            occurrences,
            source,
            ranks,
            cache_enabled,
            true,
        )
    }

    fn new_with_partial_policy(
        language: &CompiledLanguage,
        image: &'a QueryImage,
        occurrences: &'a [Occurrence],
        source: &'a str,
        ranks: &BTreeMap<(usize, usize), usize>,
        cache_enabled: bool,
        partial_keys: bool,
    ) -> Self {
        fn visit<'a>(
            owner: &'a Occurrence,
            parent: Option<usize>,
            all: &mut BTreeMap<usize, &'a Occurrence>,
            parents: &mut BTreeMap<usize, Option<usize>>,
        ) {
            all.insert(owner.id, owner);
            parents.insert(owner.id, parent);
            for child in &owner.children {
                visit(child, Some(owner.id), all, parents);
            }
        }
        let mut engine = Self {
            image,
            producers: vec![],
            discovered_blocks: BTreeSet::new(),
            block_orders: BTreeMap::new(),
            occurrences: BTreeMap::new(),
            parents: BTreeMap::new(),
            terminal_parents: BTreeMap::new(),
            overrides: BTreeMap::new(),
            override_origins: BTreeMap::new(),
            hypothetical_active: Rc::default(),
            hypothetical_depth: 0,
            source,
            hypothetical_cache: Rc::new(RefCell::new(memo::Memo::new(if cache_enabled {
                4 * 1024 * 1024
            } else {
                0
            }))),
            function_cache: RefCell::new(memo::Memo::new(if cache_enabled {
                4 * 1024 * 1024
            } else {
                0
            })),
            lifetime_plan: image
                .lifetimes
                .clone()
                .unwrap_or_else(|| crate::image::query::lifetimes::QueryPlan::compile(image)),
            last_readers: BTreeMap::new(),
            candidate_index: None,
            producer_branches: vec![],
            footprint_inputs: vec![],
            structural_templates: None,
            producer_versions: vec![],
            observations: vec![],
            observation_budget: std::cell::Cell::new(0),
            #[cfg(test)]
            exact_only: !partial_keys,
            #[cfg(test)]
            scheduled_skips: std::cell::Cell::new(0),
            store_free_producers: BTreeSet::new(),
            retired_evaluations: BTreeSet::new(),
            #[cfg(test)]
            cache_disabled: !cache_enabled,
            #[cfg(test)]
            lookup_candidates: std::cell::Cell::new(0),
            function_active: RefCell::default(),
            evaluation_depth: std::cell::Cell::new(0),
            function_work: std::cell::Cell::new(0),
            function_cache_bytes: std::cell::Cell::new(0),
        };
        for owner in occurrences {
            visit(owner, None, &mut engine.occurrences, &mut engine.parents);
        }
        fn terminals(
            selection: &OccurrenceSelection,
            owner: usize,
            parents: &mut BTreeMap<usize, usize>,
        ) {
            match selection {
                OccurrenceSelection::Terminal(id) => {
                    parents.insert(*id, owner);
                }
                OccurrenceSelection::List(items) => {
                    for item in items {
                        terminals(item, owner, parents);
                    }
                }
                _ => {}
            }
        }
        for owner in engine.occurrences.values() {
            for capture in owner.captures.values() {
                if let Some(selection) = capture.occurrence_selection() {
                    terminals(&selection, owner.id, &mut engine.terminal_parents);
                }
            }
        }
        // Discovery completes for the entire committed occurrence forest before
        // any get can observe absence. Conditional branches are included too.
        for owner in engine.occurrences.values().copied().collect::<Vec<_>>() {
            if let Some(groups) = image.groups.get(&owner.definition) {
                for group in groups {
                    let original = language.meanings[&owner.definition]
                        .groups
                        .iter()
                        .position(|original| {
                            original.name == group.name && original.span == group.span
                        })
                        .expect("validated query group");
                    let rank = ranks[&(owner.id, original)];
                    engine.discover(owner, &group.actions, &[], rank);
                }
            }
        }
        engine.plan_last_readers();
        engine.producer_versions = vec![0; engine.producers.len()];
        engine.observations = vec![None; engine.producers.len()];
        if partial_keys {
            engine.prepare_structural_templates();
        }
        engine.infer_footprints();
        engine
    }

    /// Discover invocation effects separately from evaluating their result. A binding
    /// may occur in many expressions, but its invocation contributes only once.
    fn discover_expression(
        &mut self,
        owner: &'a Occurrence,
        expression: &ExprId,
        guards: &[Guard],
        rank: usize,
    ) {
        match &self.image.expressions[*expression as usize] {
            Expr::Block {
                invocation,
                actions,
                result,
            } => {
                if self
                    .discovered_blocks
                    .insert((owner.id, invocation.clone()))
                {
                    self.discover(owner, actions, guards, rank);
                    self.discover_expression(owner, result, guards, rank);
                    self.block_orders
                        .insert((owner.id, invocation.clone()), (rank, self.producers.len()));
                }
            }
            Expr::Call {
                opcode: Opcode::Choose,
                args,
            } => {
                self.discover_expression(owner, &args[0], guards, rank);
                for (value, expected) in [(&args[1], true), (&args[2], false)] {
                    let mut nested = guards.to_vec();
                    nested.push(Guard::If(args[0], expected));
                    self.discover_expression(owner, value, &nested, rank);
                }
            }
            Expr::Match { inputs, cases } => {
                for input in inputs {
                    self.discover_expression(owner, input, guards, rank);
                }
                let selectors = cases
                    .iter()
                    .map(|case| Case {
                        alternatives: case.alternatives.clone(),
                        actions: vec![],
                        span: owner.span.clone(),
                    })
                    .collect::<Vec<_>>();
                for (selected, case) in cases.iter().enumerate() {
                    let mut nested = guards.to_vec();
                    nested.push(Guard::Case {
                        inputs: inputs.clone(),
                        cases: selectors.clone(),
                        selected,
                    });
                    self.discover_expression(owner, &case.value, &nested, rank);
                }
            }
            Expr::Call { args: values, .. }
            | Expr::Invoke { args: values, .. }
            | Expr::Tuple(values)
            | Expr::List(values) => {
                for value in values {
                    self.discover_expression(owner, value, guards, rank);
                }
            }
            Expr::Not(value) | Expr::Index { value, .. } => {
                self.discover_expression(owner, value, guards, rank)
            }
            // Effectful callback bodies are rejected during compilation and artifact validation.
            Expr::Lambda { .. } => {}
            _ => {}
        }
    }

    fn discover(
        &mut self,
        owner: &'a Occurrence,
        actions: &[ActionId],
        guards: &[Guard],
        rank: usize,
    ) {
        for action in actions {
            let action = &self.image.actions[*action as usize];
            match action {
                Action::Call { expression, .. } => {
                    self.discover_expression(owner, expression, guards, rank)
                }
                Action::If { condition, .. } => {
                    self.discover_expression(owner, condition, guards, rank)
                }
                Action::Match { inputs, cases, .. } => {
                    for input in inputs {
                        self.discover_expression(owner, input, guards, rank);
                    }
                    for case in cases {
                        for pattern in case.alternatives.iter().flatten().flatten() {
                            self.discover_expression(owner, pattern, guards, rank);
                        }
                    }
                }
                Action::Emit {
                    message,
                    target,
                    related,
                    ..
                } => {
                    for part in message {
                        if let MessagePart::Value(value) = part {
                            self.discover_expression(owner, value, guards, rank);
                        }
                    }
                    for value in target.iter().chain(related) {
                        self.discover_expression(owner, value, guards, rank);
                    }
                }
            }
            let (effect, span) = match action {
                Action::Call { expression, span } => {
                    let effect = match &self.image.expressions[*expression as usize] {
                        Expr::Call {
                            opcode: Opcode::Contribute,
                            args,
                        } => Effect::Contribution(args[0], args[1]),
                        Expr::Call {
                            opcode: Opcode::ContributeAll,
                            args,
                        } => Effect::Contributions(args[0], args[1]),
                        _ => Effect::Observe(*expression),
                    };
                    (effect, span)
                }
                Action::Emit {
                    severity,
                    message,
                    target,
                    related,
                    span,
                } => (
                    Effect::Diagnostic {
                        severity: severity.clone(),
                        message: message.clone(),
                        target: *target,
                        related: related.clone(),
                    },
                    span,
                ),
                Action::If {
                    condition,
                    then_actions,
                    else_actions,
                    ..
                } => {
                    let mut nested = guards.to_vec();
                    nested.push(Guard::If(*condition, true));
                    self.discover(owner, then_actions, &nested, rank);
                    *nested.last_mut().expect("new guard") = Guard::If(*condition, false);
                    self.discover(owner, else_actions, &nested, rank);
                    continue;
                }
                Action::Match { inputs, cases, .. } => {
                    for (selected, case) in cases.iter().enumerate() {
                        let mut nested = guards.to_vec();
                        nested.push(Guard::Case {
                            inputs: inputs.clone(),
                            cases: cases.clone(),
                            selected,
                        });
                        self.discover(owner, &case.actions, &nested, rank);
                    }
                    continue;
                }
            };
            self.producers.push(Producer {
                owner,
                order: (rank, self.producers.len()),
                approximate: false,
                effect,
                guards: guards.to_vec(),
                span: span.clone(),
                state: ProducerState::Pending,
                footprint: Pattern::Any,
                reads: BTreeSet::new(),
                waits: BTreeSet::new(),
                diagnostics: vec![],
            });
        }
    }

    fn ancestors(
        &self,
        value: &SemanticValue,
        span: &Span,
    ) -> Result<Vec<SemanticValue>, Diagnostic> {
        let identity = match value {
            SemanticValue::Identity(id) => Some(id.clone()),
            SemanticValue::Source(source) => source_identity(source),
            _ => None,
        };
        let mut current = match identity {
            Some(SemanticIdentity::Occurrence(id)) => self.parents.get(&id).copied().flatten(),
            Some(SemanticIdentity::Service { service, id }) if service == "core/syntax" => {
                self.terminal_parents.get(&id).copied()
            }
            _ => {
                return Err(Diagnostic::error(
                    "query.ancestors",
                    "Expected a syntax occurrence",
                    span.clone(),
                ))
            }
        };
        let mut values = vec![];
        while let Some(id) = current {
            values.push(SemanticValue::Identity(SemanticIdentity::Occurrence(id)));
            current = self.parents.get(&id).copied().flatten();
        }
        Ok(values)
    }

    fn lookup(&self, key: &QueryKey, all: bool, facts: bool, trace: &mut Trace) -> Outcome {
        self.lookup_visible(key, all, facts, false, trace)
    }

    fn lookup_visible(
        &self,
        key: &QueryKey,
        all: bool,
        facts: bool,
        earlier: bool,
        trace: &mut Trace,
    ) -> Outcome {
        if earlier && trace.order.is_none() {
            return Outcome::Pending;
        }
        trace.reads.insert(key.clone());
        trace.approximate |= facts;
        if let Some(value) = self.overrides.get(key) {
            return Outcome::Ready(if all || facts {
                SemanticValue::List(match value {
                    SemanticValue::Alternatives { values, .. } => values.clone(),
                    SemanticValue::Absent => vec![],
                    value => vec![value.clone()],
                })
            } else {
                value.clone()
            });
        }
        let mut values = vec![];
        let mut producers = vec![];
        let mut pending = false;
        let candidates = self
            .candidate_index
            .as_ref()
            .map(|index| index.candidates(key))
            .or_else(|| {
                self.structural_templates
                    .as_ref()
                    .map(|index| index.candidates(&Pattern::Exact(key.clone())))
            })
            .unwrap_or_else(|| (0..self.producers.len()).collect());
        #[cfg(test)]
        self.lookup_candidates
            .set(self.lookup_candidates.get() + candidates.len());
        for id in candidates {
            let producer = &self.producers[id];
            if !matches!(
                producer.effect,
                Effect::Contribution(..) | Effect::Contributions(..)
            ) || (earlier && Some(producer.order) >= trace.order)
                || !producer.footprint.matches(key)
            {
                continue;
            }
            trace.producers.insert(id);
            trace.approximate |= producer.approximate;
            for state in producer.state.leaves() {
                match state {
                    ProducerState::Pending => {
                        pending = true;
                        trace.waits.insert(id);
                    }
                    ProducerState::Contribution(actual, value) if actual == key => {
                        if !values.iter().zip(&producers).any(|(previous, producer)| {
                            *producer == id && equal_values(previous, value)
                        }) {
                            values.push(value.clone());
                            producers.push(id);
                        }
                    }
                    ProducerState::Contributions(actual, items) if actual == key => {
                        for value in items {
                            if !values.iter().zip(&producers).any(|(previous, producer)| {
                                *producer == id && equal_values(previous, value)
                            }) {
                                values.push(value.clone());
                                producers.push(id);
                            }
                        }
                    }
                    ProducerState::Conflict(waiting) => {
                        pending = true;
                        trace.waits.extend(waiting);
                    }
                    _ => {}
                }
            }
        }
        if facts {
            let mut unique = vec![];
            for value in values {
                if !unique.iter().any(|item| equal_values(item, &value)) {
                    unique.push(value);
                }
            }
            return Outcome::Ready(SemanticValue::List(unique));
        }
        if pending {
            return Outcome::Pending;
        }
        if all {
            return Outcome::Ready(SemanticValue::List(values));
        }
        match values.len() {
            0 => Outcome::Ready(SemanticValue::Absent),
            1 => Outcome::Ready(values.remove(0)),
            _ => Outcome::Conflict(producers),
        }
    }

    fn eval(
        &self,
        expression: &ExprId,
        owner: &Occurrence,
        locals: &Locals,
        trace: &mut Trace,
    ) -> Result<Outcome, Diagnostic> {
        let depth = self.evaluation_depth.get();
        if depth == 0 {
            self.function_active.borrow_mut().clear();
            self.function_work.set(0);
            self.function_cache_bytes.set(0);
        }
        if depth >= 2048 {
            return Err(Diagnostic::error(
                "query.resource",
                "Query evaluation exceeds the nesting limit",
                owner.span.clone(),
            ));
        }
        self.evaluation_depth.set(depth + 1);
        let result = stacker::maybe_grow(512 * 1024, 2 * 1024 * 1024, || {
            self.eval_inner(expression, owner, locals, trace)
        });
        self.evaluation_depth.set(depth);
        let result = result?;
        if let Outcome::Ready(value) = &result {
            value_cost(value).map_err(|message| {
                Diagnostic::error("query.resource", message, owner.span.clone())
            })?;
        }
        Ok(result)
    }

    /// Evaluate in the context of one branch. Unless that yields a value, `trace`
    /// keeps what was read: the missing input is what the caller has to wait for.
    fn eval_branch(
        &self,
        expression: &ExprId,
        owner: &Occurrence,
        locals: &Locals,
        context: &mut Trace,
        trace: &mut Trace,
    ) -> Result<Outcome, Diagnostic> {
        let result = self.eval(expression, owner, locals, context);
        if !matches!(result, Ok(Outcome::Ready(_))) {
            trace.absorb(context);
        }
        result
    }

    fn eval_inner(
        &self,
        expression: &ExprId,
        owner: &Occurrence,
        locals: &Locals,
        trace: &mut Trace,
    ) -> Result<Outcome, Diagnostic> {
        if let Some((_, value)) = trace
            .branch_values
            .iter()
            .rev()
            .find(|(input, _)| input == expression)
        {
            return Ok(value.clone().map_or(Outcome::Pending, Outcome::Ready));
        }
        let ready = |value| Ok(Outcome::Ready(value));
        match &self.image.expressions[*expression as usize] {
            Expr::BindingValue { invocation, result } => {
                let order = self
                    .block_orders
                    .get(&(owner.id, invocation.clone()))
                    .copied()
                    .ok_or_else(|| {
                        Diagnostic::error(
                            "query.binding",
                            "A binding has no defining invocation",
                            owner.span.clone(),
                        )
                    })?;
                let previous = trace.order.replace(order);
                let value = self.eval(result, owner, locals, trace);
                trace.order = previous;
                value
            }
            Expr::Block { result, .. } => self.eval(result, owner, locals, trace),
            Expr::SelfValue => ready(SemanticValue::Identity(SemanticIdentity::Occurrence(
                owner.id,
            ))),
            Expr::Capture(name) => ready(self.capture_value(owner.capture_path(name)?)),
            Expr::Local(name) => locals
                .get(name)
                .cloned()
                .map(Outcome::Ready)
                .ok_or_else(|| {
                    Diagnostic::error(
                        "query.local",
                        format!("Unbound callback parameter {name}"),
                        owner.span.clone(),
                    )
                }),
            Expr::Absent => ready(SemanticValue::Absent),
            Expr::Bool(value) => ready(SemanticValue::Bool(*value)),
            Expr::Text(value) => ready(SemanticValue::Text(value.clone())),
            Expr::Symbol(value) => ready(SemanticValue::Symbol(value.clone())),
            Expr::Tuple(items) | Expr::List(items) => {
                let mut values = vec![];
                let mut cost = (1, 0);
                for item in items {
                    match self.eval(item, owner, locals, trace)? {
                        Outcome::Ready(value) => {
                            add_value_cost(&mut cost, &value, &owner.span)?;
                            values.push(value)
                        }
                        outcome => return Ok(outcome),
                    }
                }
                ready(
                    if matches!(
                        &self.image.expressions[*expression as usize],
                        Expr::Tuple(_)
                    ) {
                        SemanticValue::Tuple(values)
                    } else {
                        SemanticValue::List(values)
                    },
                )
            }
            Expr::Index { value, index } => match self.eval(value, owner, locals, trace)? {
                Outcome::Ready(SemanticValue::Tuple(values) | SemanticValue::List(values)) => {
                    ready(values.get(*index).cloned().unwrap_or(SemanticValue::Absent))
                }
                Outcome::Ready(SemanticValue::Absent) => ready(SemanticValue::Absent),
                Outcome::Ready(_) => Err(Diagnostic::error(
                    "query.index",
                    "Positional indexing requires a tuple or list",
                    owner.span.clone(),
                )),
                outcome => Ok(outcome),
            },
            Expr::Not(value) => match self.eval(value, owner, locals, trace)? {
                Outcome::Ready(SemanticValue::Bool(value)) => ready(SemanticValue::Bool(!value)),
                Outcome::Ready(SemanticValue::Absent) => ready(SemanticValue::Absent),
                Outcome::Ready(_) => Err(Diagnostic::error(
                    "query.condition",
                    "Condition must be boolean",
                    owner.span.clone(),
                )),
                value => Ok(value),
            },
            Expr::Lambda { .. } => Err(Diagnostic::error(
                "query.callback",
                "A callback is only valid as find's second argument",
                owner.span.clone(),
            )),
            Expr::Call { opcode, args } => self.call(*opcode, args, owner, locals, trace),
            Expr::Invoke { name, args } => {
                let mut values = vec![];
                for arg in args {
                    match self.eval(arg, owner, locals, trace)? {
                        Outcome::Ready(value) => {
                            charge_function_value(&self.function_cache_bytes, &value, &owner.span)?;
                            values.push(value)
                        }
                        pending => return Ok(pending),
                    }
                }
                let key_value = &(name, owner.id, trace.order, &trace.branch_values, &values);
                let key_bytes = function_serialized_cost(
                    key_value,
                    FUNCTION_ALLOCATION_LIMIT.saturating_sub(self.function_cache_bytes.get()),
                    &owner.span,
                )?;
                charge_function_allocation(
                    &self.function_cache_bytes,
                    key_bytes.saturating_mul(2),
                    &owner.span,
                )?;
                let key = serde_json::to_string(&(
                    name,
                    owner.id,
                    trace.order,
                    &trace.branch_values,
                    &values,
                ))
                .map_err(|error| {
                    Diagnostic::error("query.resource", error.to_string(), owner.span.clone())
                })?;
                if let Some(entry) = self.function_cache.borrow_mut().get(&key) {
                    let value = &entry.outcome;
                    let observation = &entry.trace;
                    charge_function_trace(&self.function_cache_bytes, observation, &owner.span)?;
                    if let Outcome::Ready(value) = value {
                        charge_function_value(&self.function_cache_bytes, value, &owner.span)?;
                    }
                    trace.absorb(observation);
                    return Ok(value.clone());
                }
                if self.function_active.borrow().len() >= 256 || self.function_work.get() >= 100_000
                {
                    return Err(Diagnostic::error(
                        "query.resource",
                        "Recursive query computation exceeds its work/depth limit",
                        owner.span.clone(),
                    ));
                }
                if !self.function_active.borrow_mut().insert(key.clone()) {
                    return Err(Diagnostic::error(
                        "query.recursion",
                        "Recursive query revisits the same arguments without progress",
                        owner.span.clone(),
                    ));
                }
                self.function_work.set(self.function_work.get() + 1);
                let function = &self.image.functions[name];
                let bindings = function.parameters.iter().cloned().zip(values).collect();
                charge_function_trace(&self.function_cache_bytes, trace, &owner.span)?;
                let mut observation = Trace {
                    order: trace.order,
                    branch_values: trace
                        .branch_values
                        .iter()
                        .filter(|(expression, _)| !self.uses_local(*expression))
                        .cloned()
                        .collect(),
                    ..Trace::default()
                };
                let result = self.eval(&function.body, owner, &bindings, &mut observation);
                self.function_active.borrow_mut().remove(&key);
                if let Ok(value) = &result {
                    match value {
                        Outcome::Ready(value) => {
                            charge_function_value(&self.function_cache_bytes, value, &owner.span)?
                        }
                        Outcome::Conflict(ids) => charge_function_allocation(
                            &self.function_cache_bytes,
                            ids.len().saturating_mul(128),
                            &owner.span,
                        )?,
                        Outcome::Pending => {}
                    }
                    charge_function_trace(&self.function_cache_bytes, &observation, &owner.span)?;
                    trace.absorb(&observation);
                    let cost = std::cell::Cell::new(0);
                    if let Outcome::Ready(value) = value {
                        charge_function_value(&cost, value, &owner.span)?;
                    }
                    charge_function_trace(&cost, &observation, &owner.span)?;
                    let snapshot_dependent = self
                        .lifetime_plan
                        .store_dependent_functions
                        .get(name)
                        .copied()
                        .unwrap_or(true);
                    #[cfg(test)]
                    let retain = !self.cache_disabled;
                    #[cfg(not(test))]
                    let retain = true;
                    if retain {
                        self.function_cache.borrow_mut().insert(
                            key,
                            FunctionMemo {
                                function: name.clone(),
                                snapshot_dependent,
                                outcome: value.clone(),
                                trace: observation,
                            },
                            cost.get(),
                        );
                    }
                } else {
                    trace.absorb(&observation);
                }
                result
            }
            Expr::Match { inputs, cases } => {
                let mut rows = vec![(Vec::new(), trace.clone())];
                let mut distributed = false;
                for input in inputs {
                    let mut next = vec![];
                    for (prefix, mut context) in rows {
                        let (candidates, narrowed) =
                            match self.eval_branch(input, owner, locals, &mut context, trace)? {
                                Outcome::Ready(SemanticValue::Alternatives { values, .. }) => {
                                    distributed = true;
                                    (values, true)
                                }
                                Outcome::Ready(value) => (vec![value], false),
                                pending => return Ok(pending),
                            };
                        if next.len().saturating_add(candidates.len()) > MATCH_LIMIT {
                            return Err(Diagnostic::error(
                                "query.resource",
                                "Value match alternatives exceed the evaluation limit",
                                owner.span.clone(),
                            ));
                        }
                        for candidate in candidates {
                            let mut values = prefix.clone();
                            values.push(candidate.clone());
                            let mut branch = context.clone();
                            if narrowed {
                                branch.branch_values.push((*input, Some(candidate)));
                            }
                            next.push((values, branch));
                        }
                    }
                    rows = next;
                }
                let mut results = vec![];
                let mut cost = (1, 0);
                for (values, mut context) in rows {
                    let mut selected = None;
                    'cases: for case in cases {
                        for alternative in &case.alternatives {
                            let mut matches = alternative.len() == values.len();
                            for (pattern, value) in alternative.iter().zip(&values) {
                                if let Some(pattern) = pattern {
                                    match self.eval_branch(
                                        pattern,
                                        owner,
                                        locals,
                                        &mut context,
                                        trace,
                                    )? {
                                        Outcome::Ready(pattern) => {
                                            matches &= equal_values(&pattern, value)
                                        }
                                        pending => return Ok(pending),
                                    }
                                }
                            }
                            if matches {
                                selected = Some(case.value);
                                break 'cases;
                            }
                        }
                    }
                    let selected = selected.ok_or_else(|| {
                        Diagnostic::error(
                            "query.match",
                            "No value match case accepts these selectors",
                            owner.span.clone(),
                        )
                    })?;
                    let outcome =
                        self.eval_branch(&selected, owner, locals, &mut context, trace)?;
                    trace.absorb(&context);
                    match outcome {
                        Outcome::Ready(value) => {
                            add_value_cost(&mut cost, &value, &owner.span)?;
                            if !results
                                .iter()
                                .any(|previous| equal_values(previous, &value))
                            {
                                results.push(value);
                            }
                        }
                        pending => return Ok(pending),
                    }
                }
                ready(if distributed {
                    SemanticValue::Alternatives {
                        service: MODULE.into(),
                        values: results,
                    }
                } else {
                    results.into_iter().next().unwrap_or(SemanticValue::Absent)
                })
            }
        }
    }

    // Address evaluation can rule out a path even when another component is
    // pending. Ordinary data tuples still preserve absent fields and shapes.
    fn uses_local(&self, expression: ExprId) -> bool {
        let mut pending = vec![(expression, BTreeSet::<String>::new())];
        let mut seen = BTreeSet::new();
        while let Some((id, bound)) = pending.pop() {
            if !seen.insert((id, bound.clone())) {
                continue;
            }
            let mut next = vec![];
            match &self.image.expressions[id as usize] {
                Expr::Local(name) if !bound.contains(name) => return true,
                Expr::Tuple(values)
                | Expr::List(values)
                | Expr::Invoke { args: values, .. }
                | Expr::Call { args: values, .. } => next.extend(values),
                Expr::Index { value, .. }
                | Expr::Not(value)
                | Expr::BindingValue { result: value, .. }
                | Expr::Block { result: value, .. } => next.push(*value),
                Expr::Lambda { parameter, body } => {
                    let mut nested = bound.clone();
                    nested.insert(parameter.clone());
                    pending.push((*body, nested));
                }
                Expr::Match { inputs, cases } => {
                    next.extend(inputs);
                    for case in cases {
                        next.push(case.value);
                        next.extend(case.alternatives.iter().flatten().flatten());
                    }
                }
                _ => {}
            }
            pending.extend(next.into_iter().map(|id| (id, bound.clone())));
        }
        false
    }

    fn eval_key(
        &self,
        expression: &ExprId,
        owner: &Occurrence,
        locals: &Locals,
        trace: &mut Trace,
    ) -> Result<Outcome, Diagnostic> {
        let narrowed = trace
            .branch_values
            .iter()
            .any(|(input, _)| input == expression);
        let parts = match &self.image.expressions[*expression as usize] {
            Expr::Tuple(parts) if !narrowed => parts,
            _ => return self.eval(expression, owner, locals, trace),
        };
        let mut values = vec![];
        let mut cost = (1, 0);
        let mut blocked = None;
        for part in parts {
            match self.eval_key(part, owner, locals, trace)? {
                Outcome::Ready(value) if address(&value, &owner.span)?.is_none() => {
                    trace.approximate |= blocked.is_some();
                    return Ok(Outcome::Ready(SemanticValue::Absent));
                }
                Outcome::Ready(value) => {
                    add_value_cost(&mut cost, &value, &owner.span)?;
                    values.push(value);
                }
                outcome => blocked = Some(outcome),
            }
        }
        Ok(blocked.unwrap_or(Outcome::Ready(SemanticValue::Tuple(values))))
    }

    fn call(
        &self,
        name: Opcode,
        args: &[ExprId],
        owner: &Occurrence,
        locals: &Locals,
        trace: &mut Trace,
    ) -> Result<Outcome, Diagnostic> {
        let bad = || {
            Diagnostic::error(
                "query.argument",
                format!("Invalid arguments for {}", name.name()),
                owner.span.clone(),
            )
        };
        if matches!(
            name,
            Opcode::Get | Opcode::GetEarlier | Opcode::GetAll | Opcode::Facts
        ) {
            return match self.eval_key(&args[0], owner, locals, trace)? {
                Outcome::Ready(value) => match address(&value, &owner.span)? {
                    Some(key) => Ok(self.lookup_visible(
                        &key,
                        name == Opcode::GetAll,
                        name == Opcode::Facts,
                        name == Opcode::GetEarlier,
                        trace,
                    )),
                    None => Ok(Outcome::Ready(SemanticValue::Absent)),
                },
                outcome => Ok(outcome),
            };
        }
        if name == Opcode::Choose {
            return match self.eval(&args[0], owner, locals, trace)? {
                Outcome::Ready(SemanticValue::Bool(condition)) => {
                    self.eval(&args[if condition { 1 } else { 2 }], owner, locals, trace)
                }
                Outcome::Ready(SemanticValue::Absent) => Ok(Outcome::Ready(SemanticValue::Absent)),
                Outcome::Ready(_) => Err(bad()),
                value => Ok(value),
            };
        }
        if matches!(
            name,
            Opcode::Find | Opcode::Map | Opcode::Every | Opcode::Filter
        ) {
            let values = match self.eval(&args[0], owner, locals, trace)? {
                Outcome::Ready(SemanticValue::List(values)) => values,
                Outcome::Ready(SemanticValue::Absent) => {
                    return Ok(Outcome::Ready(SemanticValue::Absent))
                }
                Outcome::Ready(_) => return Err(bad()),
                pending => return Ok(pending),
            };
            let Expr::Lambda { parameter, body } = &self.image.expressions[args[1] as usize] else {
                return Err(bad());
            };
            let mut locals = locals.clone();
            let mut mapped = vec![];
            let mut cost = (1, 0);
            let mut pending = false;
            for value in values {
                locals.insert(parameter.clone(), value.clone());
                let result = self.eval(body, owner, &locals, trace)?;
                match (name, result) {
                    (Opcode::Find, Outcome::Ready(SemanticValue::Absent)) => {}
                    (Opcode::Find, result) => return Ok(result),
                    (Opcode::Map, Outcome::Ready(value)) => {
                        add_value_cost(&mut cost, &value, &owner.span)?;
                        mapped.push(value)
                    }
                    (Opcode::Filter, Outcome::Ready(SemanticValue::Bool(true))) => {
                        mapped.push(value)
                    }
                    (Opcode::Filter, Outcome::Ready(SemanticValue::Bool(false))) => {}
                    (Opcode::Filter, Outcome::Ready(SemanticValue::Absent)) => {}
                    (Opcode::Every, Outcome::Ready(SemanticValue::Absent)) => {
                        return Ok(Outcome::Ready(SemanticValue::Absent))
                    }
                    (Opcode::Every, Outcome::Ready(SemanticValue::Bool(false))) => {
                        return Ok(Outcome::Ready(SemanticValue::Bool(false)))
                    }
                    (Opcode::Every, Outcome::Ready(SemanticValue::Bool(true))) => {}
                    // A later element must not decide before an earlier one:
                    // its answer would change once the earlier one settles.
                    (Opcode::Every, Outcome::Pending) => return Ok(Outcome::Pending),
                    (_, Outcome::Pending) => pending = true,
                    (_, Outcome::Conflict(ids)) => return Ok(Outcome::Conflict(ids)),
                    _ => return Err(bad()),
                }
            }
            return Ok(if pending {
                Outcome::Pending
            } else {
                Outcome::Ready(match name {
                    Opcode::Map | Opcode::Filter => SemanticValue::List(mapped),
                    Opcode::Every => SemanticValue::Bool(true),
                    _ => SemanticValue::Absent,
                })
            });
        }
        // Presence inspectors and explicit value materialization observe absence.
        // Other pure primitives end only this dependent expression, not its caller.
        let strict = !matches!(
            name,
            Opcode::IsPresent | Opcode::Equal | Opcode::IsList | Opcode::Values
        );
        let mut values = vec![];
        let mut blocked = None;
        for arg in args {
            match self.eval(arg, owner, locals, trace)? {
                Outcome::Ready(SemanticValue::Absent) if strict => {
                    trace.approximate |= blocked.is_some();
                    return Ok(Outcome::Ready(SemanticValue::Absent));
                }
                Outcome::Ready(value) => values.push(value),
                outcome if strict => blocked = Some(outcome),
                outcome => return Ok(outcome),
            }
        }
        if let Some(blocked) = blocked {
            return Ok(blocked);
        }
        let result = match (name, values.as_slice()) {
            (Opcode::Ancestors, [value]) => {
                SemanticValue::List(self.ancestors(value, &owner.span)?)
            }
            (Opcode::Children, [value]) => {
                let identity = match value {
                    SemanticValue::Identity(identity) => Some(identity.clone()),
                    SemanticValue::Source(source) => source_identity(source),
                    _ => None,
                };
                let children = match identity {
                    Some(SemanticIdentity::Occurrence(id)) => self
                        .occurrences
                        .get(&id)
                        .ok_or_else(bad)?
                        .children
                        .iter()
                        .map(|owner| {
                            SemanticValue::Identity(SemanticIdentity::Occurrence(owner.id))
                        })
                        .collect(),
                    Some(SemanticIdentity::Service { service, .. }) if service == "core/syntax" => {
                        vec![]
                    }
                    _ => return Err(bad()),
                };
                SemanticValue::List(children)
            }
            (Opcode::Text, [SemanticValue::Source(source)]) => {
                SemanticValue::Text(source.text.clone())
            }
            (Opcode::Text, [SemanticValue::Text(text)]) => SemanticValue::Text(text.clone()),
            (Opcode::Text, [SemanticValue::Integer(value)]) => {
                SemanticValue::Text(value.to_string())
            }
            (Opcode::Text, [SemanticValue::Identity(SemanticIdentity::Occurrence(id))]) => {
                let owner = self.occurrences.get(id).ok_or_else(bad)?;
                SemanticValue::Text(
                    self.source
                        .get(owner.span.start..owner.span.end)
                        .unwrap_or("")
                        .into(),
                )
            }
            (Opcode::IsPresent, [value]) => {
                SemanticValue::Bool(!matches!(value, SemanticValue::Absent))
            }
            (Opcode::Equal, [left, right]) => SemanticValue::Bool(equal_values(left, right)),
            (Opcode::Length, [SemanticValue::List(values) | SemanticValue::Tuple(values)]) => {
                SemanticValue::Integer(values.len() as u64)
            }
            (Opcode::HasMultiple, [SemanticValue::List(values)]) => {
                SemanticValue::Bool(values.len() > 1)
            }
            (Opcode::Values, [SemanticValue::Alternatives { values, .. }]) => {
                SemanticValue::List(values.clone())
            }
            (Opcode::Values, [SemanticValue::Absent]) => SemanticValue::List(vec![]),
            (Opcode::Values, [value]) => SemanticValue::List(vec![value.clone()]),
            (Opcode::Alternatives, [SemanticValue::List(values)]) => {
                let mut unique = vec![];
                for value in values {
                    if !unique.iter().any(|item| equal_values(item, value)) {
                        unique.push(value.clone());
                    }
                }
                match unique.len() {
                    0 => SemanticValue::Absent,
                    1 => unique.remove(0),
                    _ => SemanticValue::Alternatives {
                        service: "core/query".into(),
                        values: unique,
                    },
                }
            }
            (Opcode::Flatten, [SemanticValue::List(values)]) => {
                let mut items = vec![];
                for value in values {
                    match value {
                        SemanticValue::List(values) => items.extend(values.clone()),
                        _ => return Err(bad()),
                    }
                }
                SemanticValue::List(items)
            }
            (Opcode::IsList, [value]) => {
                SemanticValue::Bool(matches!(value, SemanticValue::List(_)))
            }
            (Opcode::Tail, [SemanticValue::List(values) | SemanticValue::Tuple(values)]) => {
                SemanticValue::List(values.iter().skip(1).cloned().collect())
            }
            (Opcode::Last, [SemanticValue::List(values) | SemanticValue::Tuple(values)]) => {
                values.last().cloned().unwrap_or(SemanticValue::Absent)
            }
            (Opcode::First, [SemanticValue::List(values) | SemanticValue::Tuple(values)]) => {
                values.first().cloned().unwrap_or(SemanticValue::Absent)
            }
            (Opcode::Concat, [SemanticValue::List(values)]) => {
                let texts = values
                    .iter()
                    .map(|value| match value {
                        SemanticValue::Text(text) => Ok(text.as_str()),
                        _ => Err(bad()),
                    })
                    .collect::<Result<Vec<_>, _>>()?;
                SemanticValue::Text(texts.concat())
            }
            (Opcode::Contains, [SemanticValue::List(values), value]) => {
                SemanticValue::Bool(values.iter().any(|item| equal_values(item, value)))
            }
            (Opcode::Unique, [SemanticValue::List(values)]) => {
                let mut unique = vec![];
                for value in values {
                    if !unique.iter().any(|item| equal_values(item, value)) {
                        unique.push(value.clone());
                    }
                }
                SemanticValue::List(unique)
            }
            (Opcode::IsSubset, [SemanticValue::List(left), SemanticValue::List(right)]) => {
                SemanticValue::Bool(
                    left.iter()
                        .all(|value| right.iter().any(|item| equal_values(value, item))),
                )
            }
            (Opcode::Lookup, [SemanticValue::List(fields), key]) => {
                let mut result = None;
                for field in fields {
                    let SemanticValue::Tuple(pair) = field else {
                        return Err(bad());
                    };
                    if pair.len() != 2 {
                        return Err(bad());
                    }
                    if equal_values(&pair[0], key) {
                        if result.is_some() {
                            return Err(Diagnostic::error(
                                "query.map_duplicate",
                                "Map lookup has multiple entries for the same key",
                                owner.span.clone(),
                            ));
                        }
                        result = Some(pair[1].clone());
                    }
                }
                result.unwrap_or(SemanticValue::Absent)
            }
            (Opcode::Keys, [SemanticValue::List(fields)]) => {
                let mut keys = vec![];
                for field in fields {
                    let SemanticValue::Tuple(pair) = field else {
                        return Err(bad());
                    };
                    if pair.len() != 2 {
                        return Err(bad());
                    }
                    keys.push(pair[0].clone());
                }
                SemanticValue::List(keys)
            }
            (Opcode::Zip, [SemanticValue::List(left), SemanticValue::List(right)]) => {
                SemanticValue::List(
                    left.iter()
                        .zip(right)
                        .map(|(left, right)| {
                            SemanticValue::Tuple(vec![left.clone(), right.clone()])
                        })
                        .collect(),
                )
            }
            (
                Opcode::Hypothetical | Opcode::HypotheticalAll | Opcode::HypotheticalChecked,
                [key, SemanticValue::List(assumptions)],
            ) => {
                return self.hypothetical(
                    key,
                    assumptions,
                    trace,
                    &owner.span,
                    name != Opcode::Hypothetical,
                    name == Opcode::HypotheticalChecked,
                );
            }
            _ => return Err(bad()),
        };
        Ok(Outcome::Ready(result))
    }

    /// Every key this expression can still evaluate to, now or in a later round.
    /// `YL.Engine.footprint_covers` in `proofs/` rests on this: a value missing here
    /// would let a reader conclude absence too early. `consulted` collects the producers
    /// the answer depends on.
    fn abstract_expr(
        &self,
        expr: &ExprId,
        owner: &Occurrence,
        locals: &Locals,
        branch: &Branch,
        consulted: &mut BTreeSet<usize>,
        depth: usize,
    ) -> Pattern {
        if depth > 24 {
            return Pattern::Any;
        }
        if let Some((_, None)) = branch.iter().rev().find(|(input, _)| input == expr) {
            return Pattern::Any;
        }
        if let Some(value) = self.settled_value(expr, owner, locals, branch, consulted) {
            return Pattern::of_value(&value);
        }
        match &self.image.expressions[*expr as usize] {
            Expr::Block { result, .. } | Expr::BindingValue { result, .. } => {
                self.abstract_expr(result, owner, locals, branch, consulted, depth + 1)
            }
            Expr::Index { value, index } => match &self.image.expressions[*value as usize] {
                Expr::Tuple(values) | Expr::List(values)
                    if !branch.iter().any(|(input, _)| input == value) =>
                {
                    values
                        .get(*index)
                        .map(|value| {
                            self.abstract_expr(value, owner, locals, branch, consulted, depth + 1)
                        })
                        .unwrap_or(Pattern::Empty)
                }
                _ => self
                    .abstract_expr(value, owner, locals, branch, consulted, depth + 1)
                    .at_index(*index),
            },
            Expr::Tuple(values) => Pattern::Tuple(
                values
                    .iter()
                    .map(|value| {
                        self.abstract_expr(value, owner, locals, branch, consulted, depth + 1)
                    })
                    .collect(),
            ),
            Expr::Call {
                opcode: Opcode::Get,
                args,
            } => {
                let key = self.abstract_expr(&args[0], owner, locals, branch, consulted, depth + 1);
                self.abstract_contributions(&key, consulted, depth)
            }
            Expr::Call {
                opcode: Opcode::Find,
                args,
            } => {
                // Growing facts can still add an element to the searched list.
                let Some(SemanticValue::List(values)) =
                    self.settled_value(&args[0], owner, locals, branch, consulted)
                else {
                    return Pattern::Any;
                };
                let Expr::Lambda { parameter, body } = &self.image.expressions[args[1] as usize]
                else {
                    return Pattern::Any;
                };
                let mut possible = vec![];
                for value in values {
                    let mut locals = locals.clone();
                    locals.insert(parameter.clone(), value.clone());
                    let pattern =
                        self.abstract_expr(body, owner, &locals, branch, consulted, depth + 1);
                    if matches!(pattern, Pattern::Any) {
                        return Pattern::Any;
                    }
                    if !matches!(pattern, Pattern::Empty) && !possible.contains(&pattern) {
                        possible.push(pattern);
                    }
                }
                union(possible)
            }
            _ => Pattern::Any,
        }
    }

    /// The value of an expression, if no later round can change it.
    fn settled_value(
        &self,
        expression: &ExprId,
        owner: &Occurrence,
        locals: &Locals,
        branch: &Branch,
        consulted: &mut BTreeSet<usize>,
    ) -> Option<SemanticValue> {
        let mut trace = Trace {
            branch_values: branch.clone(),
            ..Trace::default()
        };
        let result = self.eval(expression, owner, locals, &mut trace);
        consulted.extend(trace.producers);
        match result {
            Ok(Outcome::Ready(value)) if !trace.approximate => Some(value),
            _ => None,
        }
    }

    /// Every value `get` can still return for one of these keys: assumptions,
    /// what matching producers contribute now, and what unsettled ones may write.
    fn abstract_contributions(
        &self,
        key: &Pattern,
        consulted: &mut BTreeSet<usize>,
        depth: usize,
    ) -> Pattern {
        let mut possible = vec![];
        for (assumed, value) in &self.overrides {
            if key.matches(assumed) {
                possible.push(Pattern::of_value(value));
            }
        }
        let candidates = self
            .structural_templates
            .as_ref()
            .map(|index| index.candidates(key))
            .unwrap_or_else(|| (0..self.producers.len()).collect::<Vec<_>>());
        for id in candidates {
            let producer = &self.producers[id];
            let value = match &producer.effect {
                Effect::Contribution(_, value) => Some(value),
                Effect::Contributions(..) => None,
                _ => continue,
            };
            if !key.overlaps(&producer.footprint) {
                continue;
            }
            consulted.insert(id);
            for state in producer.state.leaves() {
                match state {
                    ProducerState::Contribution(written, value) if key.matches(written) => {
                        possible.push(Pattern::of_value(value));
                    }
                    ProducerState::Contributions(written, values) if key.matches(written) => {
                        possible.extend(values.iter().map(Pattern::of_value));
                    }
                    _ => {}
                }
            }
            if producer.is_settled() {
                continue;
            }
            let Some(value) = value else {
                return Pattern::Any;
            };
            for branch in &self.producer_branches[id] {
                let locals = Locals::new();
                match self.abstract_expr(
                    value,
                    producer.owner,
                    &locals,
                    branch,
                    consulted,
                    depth + 1,
                ) {
                    // Following the other branches of a cycle of reads as well
                    // would take exponential time.
                    Pattern::Any => return Pattern::Any,
                    pattern => possible.push(pattern),
                }
            }
        }
        union(possible)
    }

    /// The branches in which a producer can still act. A reread selector has a
    /// different value in each of them, and so may the key and the value.
    fn possible_branches(
        &self,
        producer: &Producer<'a>,
        consulted: &mut BTreeSet<usize>,
    ) -> Vec<Branch> {
        if !producer
            .guards
            .iter()
            .any(|guard| matches!(guard, Guard::Case { .. }))
        {
            return vec![vec![]];
        }
        let consulted = RefCell::new(consulted);
        let settled = |expression: &ExprId, branch: &Branch| {
            let mut consulted = consulted.borrow_mut();
            self.settled_value(
                expression,
                producer.owner,
                &Locals::new(),
                branch,
                &mut consulted,
            )
        };
        // Evaluation reports an exceeded limit. Until then every selector stays
        // unknown, which excludes no key.
        let unknown = || {
            vec![producer
                .guards
                .iter()
                .flat_map(|guard| match guard {
                    Guard::Case { inputs, .. } => inputs.clone(),
                    Guard::If(..) => vec![],
                })
                .map(|input| (input, None))
                .collect()]
        };
        let mut branches: Vec<Branch> = vec![vec![]];
        for guard in &producer.guards {
            let mut next = vec![];
            for branch in branches {
                match guard {
                    Guard::If(condition, expected) => {
                        let excluded = match settled(condition, &branch) {
                            Some(SemanticValue::Bool(value)) => value != *expected,
                            Some(SemanticValue::Absent) => true,
                            _ => false,
                        };
                        if !excluded {
                            next.push(branch);
                        }
                    }
                    Guard::Case {
                        inputs,
                        cases,
                        selected,
                    } => {
                        let mut rows = vec![branch];
                        for input in inputs {
                            rows = rows
                                .into_iter()
                                .flat_map(|row| {
                                    let members = match settled(input, &row) {
                                        Some(SemanticValue::Alternatives { values, .. }) => {
                                            values.into_iter().map(Some).collect()
                                        }
                                        value => vec![value],
                                    };
                                    members.into_iter().map(move |member| {
                                        let mut row = row.clone();
                                        row.push((*input, member));
                                        row
                                    })
                                })
                                .take(MATCH_LIMIT + 1)
                                .collect();
                            if rows.len() > MATCH_LIMIT {
                                return unknown();
                            }
                        }
                        next.extend(rows.into_iter().filter(|row| {
                            let values = &row[row.len() - inputs.len()..];
                            can_select(cases, *selected, values, |pattern| settled(pattern, row))
                        }));
                    }
                }
                if next.len() > MATCH_LIMIT {
                    return unknown();
                }
            }
            branches = next;
        }
        branches
    }

    fn infer_footprints(&mut self) -> bool {
        // Refinement itself may read keys whose candidate sets are changing.
        // Never let yesterday's exact index exclude a newly possible writer.
        self.candidate_index = None;
        let mut footprint_inputs = vec![BTreeSet::new(); self.producers.len()];
        self.producer_branches = self
            .producers
            .iter()
            .zip(&mut footprint_inputs)
            .map(|(producer, consulted)| match producer.effect {
                Effect::Contribution(..) | Effect::Contributions(..) => {
                    self.possible_branches(producer, consulted)
                }
                _ => vec![],
            })
            .collect();
        // Start with conservative structural patterns and refine with discovered
        // candidates. A pending tuple component never becomes definite absence.
        let footprints = self
            .producers
            .iter()
            .zip(&self.producer_branches)
            .zip(&mut footprint_inputs)
            .map(|((producer, branches), consulted)| match &producer.effect {
                Effect::Contribution(key, _) | Effect::Contributions(key, _) => {
                    let locals = Locals::new();
                    union(
                        branches
                            .iter()
                            .map(|branch| {
                                self.abstract_expr(
                                    key,
                                    producer.owner,
                                    &locals,
                                    branch,
                                    consulted,
                                    0,
                                )
                            })
                            .collect(),
                    )
                }
                _ => Pattern::Empty,
            })
            .collect::<Vec<_>>();
        self.footprint_inputs = footprint_inputs;
        let mut changed = false;
        for (producer, footprint) in self.producers.iter_mut().zip(footprints) {
            changed |= producer.footprint != footprint;
            producer.footprint = footprint;
        }
        self.collect_snapshot_memos();
        #[cfg(test)]
        let index_enabled = !self.cache_disabled;
        #[cfg(not(test))]
        let index_enabled = true;
        #[cfg(test)]
        let partial = !self.exact_only;
        #[cfg(not(test))]
        let partial = true;
        self.candidate_index =
            index_enabled.then(|| CandidateIndex::with_partial_keys(&self.producers, partial));
        changed
    }

    fn guard_branches(
        &self,
        guard: &Guard,
        owner: &Occurrence,
        mut context: Trace,
        trace: &mut Trace,
    ) -> Result<Vec<(Outcome, Trace)>, Diagnostic> {
        let locals = Locals::new();
        match guard {
            Guard::If(condition, expected) => {
                let outcome =
                    match self.eval_branch(condition, owner, &locals, &mut context, trace)? {
                        Outcome::Ready(SemanticValue::Bool(value)) => {
                            Outcome::Ready(SemanticValue::Bool(value == *expected))
                        }
                        Outcome::Ready(SemanticValue::Absent) => {
                            Outcome::Ready(SemanticValue::Bool(false))
                        }
                        Outcome::Ready(_) => {
                            return Err(Diagnostic::error(
                                "query.condition",
                                "An if condition must be boolean",
                                owner.span.clone(),
                            ))
                        }
                        value => value,
                    };
                Ok(vec![(outcome, context)])
            }
            Guard::Case {
                inputs,
                cases,
                selected,
            } => {
                // An unsettled selector blocks its row, but the other selectors still
                // narrow it: a nested condition may only rule the row out if it
                // does so for every member the settled selectors distribute over.
                let mut rows = vec![(vec![], context, None)];
                for input in inputs {
                    let mut next = vec![];
                    for (prefix, mut context, blocked) in rows {
                        let (candidates, blocked) =
                            match self.eval_branch(input, owner, &locals, &mut context, trace)? {
                                Outcome::Ready(SemanticValue::Alternatives { values, .. }) => {
                                    (values.into_iter().map(Some).collect(), blocked)
                                }
                                Outcome::Ready(value) => (vec![Some(value)], blocked),
                                pending => (vec![None], blocked.or(Some(pending))),
                            };
                        if next.len().saturating_add(candidates.len()) > MATCH_LIMIT {
                            return Err(Diagnostic::error(
                                "query.resource",
                                "Match alternatives exceed the evaluation limit",
                                owner.span.clone(),
                            ));
                        }
                        for value in candidates {
                            let mut context = context.clone();
                            context.branch_values.push((*input, value.clone()));
                            let mut values = prefix.clone();
                            values.push(value);
                            next.push((values, context, blocked.clone()));
                        }
                    }
                    rows = next;
                }
                let mut results = vec![];
                for (values, mut context, blocked) in rows {
                    let values = values.into_iter().collect::<Option<Vec<_>>>();
                    let (None, Some(values)) = (&blocked, values) else {
                        results.push((blocked.unwrap_or(Outcome::Pending), context));
                        continue;
                    };
                    let mut outcome = Outcome::Ready(SemanticValue::Bool(false));
                    'cases: for (index, case) in cases.iter().enumerate() {
                        for alternative in &case.alternatives {
                            let mut matches = alternative.len() == values.len();
                            for (pattern, value) in alternative.iter().zip(&values) {
                                if let Some(pattern) = pattern {
                                    match self.eval_branch(
                                        pattern,
                                        owner,
                                        &locals,
                                        &mut context,
                                        trace,
                                    )? {
                                        Outcome::Ready(pattern) => {
                                            matches &= equal_values(&pattern, value)
                                        }
                                        pending => {
                                            outcome = pending;
                                            break 'cases;
                                        }
                                    }
                                }
                            }
                            if matches {
                                outcome = Outcome::Ready(SemanticValue::Bool(index == *selected));
                                break 'cases;
                            }
                        }
                    }
                    results.push((outcome, context));
                }
                Ok(results)
            }
        }
    }

    fn evaluate_producer(
        &self,
        producer: &Producer<'a>,
        trace: &mut Trace,
    ) -> Result<ProducerState, Diagnostic> {
        trace.order = Some(producer.order);
        let mut contexts = vec![(Outcome::Ready(SemanticValue::Bool(true)), trace.clone())];
        for guard in &producer.guards {
            let mut next = vec![];
            for (previous, context) in contexts {
                for (outcome, context) in
                    self.guard_branches(guard, producer.owner, context, trace)?
                {
                    trace.absorb(&context);
                    match outcome {
                        Outcome::Ready(SemanticValue::Bool(false)) => {
                            // Decided although an outer condition is unsettled.
                            trace.approximate |= !matches!(previous, Outcome::Ready(_));
                        }
                        Outcome::Ready(_) => next.push((previous.clone(), context)),
                        blocked => next.push((blocked, context)),
                    }
                    if next.len() > MATCH_LIMIT {
                        return Err(Diagnostic::error(
                            "query.resource",
                            "Nested match alternatives exceed the evaluation limit",
                            producer.owner.span.clone(),
                        ));
                    }
                }
            }
            contexts = next;
        }
        let mut states = vec![];
        let mut cost = (0, 0);
        for (guard, mut context) in contexts {
            let state = match guard {
                Outcome::Pending => ProducerState::Pending,
                Outcome::Conflict(ids) => ProducerState::Conflict(ids),
                _ => {
                    let state = self.evaluate_effect(producer, &mut context);
                    trace.absorb(&context);
                    state?
                }
            };
            if states.contains(&state) || matches!(state, ProducerState::Absent) {
                continue;
            }
            match &state {
                ProducerState::Contribution(key, value) => {
                    add_key_cost(&mut cost, key, &producer.span)?;
                    add_value_cost(&mut cost, value, &producer.span)?
                }
                ProducerState::Contributions(key, values) => {
                    add_key_cost(&mut cost, key, &producer.span)?;
                    for value in values {
                        add_value_cost(&mut cost, value, &producer.span)?;
                    }
                }
                ProducerState::Diagnostic(diagnostic) => {
                    cost.0 = cost.0.saturating_add(
                        1 + diagnostic.annotations.len() + diagnostic.secondary.len(),
                    );
                    // Linked editor diagnostics repeat the group message. Account for
                    // that amplification as well as retained labels and file names.
                    let message_copies = if diagnostic.annotations.is_empty() {
                        1
                    } else {
                        diagnostic.annotations.len().saturating_mul(2)
                    };
                    cost.1 = cost
                        .1
                        .saturating_add(diagnostic.message.len().saturating_mul(message_copies));
                    cost.1 = cost.1.saturating_add(
                        diagnostic
                            .primary
                            .file
                            .len()
                            .saturating_mul(diagnostic.annotations.len().max(1)),
                    );
                    for annotation in diagnostic.annotations.iter() {
                        cost.1 = cost
                            .1
                            .saturating_add(annotation.span.file.len().saturating_mul(2));
                        cost.1 = cost.1.saturating_add(
                            annotation
                                .label
                                .as_ref()
                                .map_or(0, String::len)
                                .saturating_mul(2),
                        );
                    }
                    for span in &diagnostic.secondary {
                        cost.1 = cost.1.saturating_add(span.file.len());
                    }
                    if cost.0 > VALUE_NODE_LIMIT || cost.1 > VALUE_BYTE_LIMIT {
                        return Err(Diagnostic::error(
                            "query.resource",
                            "Branch diagnostics exceed the evaluation limit",
                            producer.span.clone(),
                        ));
                    }
                }
                _ => {}
            }
            states.push(state);
        }
        let state = match states.len() {
            0 => ProducerState::Absent,
            1 => states.remove(0),
            _ => ProducerState::Many(states),
        };
        // A waiting producer is open with or without the mark. Producers that wait
        // for each other would hand the mark around and never converge.
        trace.approximate &= !state.is_waiting();
        Ok(state)
    }

    fn evaluate_effect(
        &self,
        producer: &Producer<'a>,
        trace: &mut Trace,
    ) -> Result<ProducerState, Diagnostic> {
        match &producer.effect {
            Effect::Contribution(key, value) | Effect::Contributions(key, value) => {
                let key = match self.eval_key(key, producer.owner, &Locals::new(), trace)? {
                    Outcome::Ready(value) => address(&value, &producer.span)?,
                    // A missing value contributes nothing, whatever its key becomes.
                    blocked => {
                        let missing =
                            match self.eval(value, producer.owner, &Locals::new(), trace)? {
                                Outcome::Ready(SemanticValue::Absent) => true,
                                Outcome::Ready(SemanticValue::List(values)) => {
                                    values.is_empty()
                                        && matches!(producer.effect, Effect::Contributions(..))
                                }
                                _ => false,
                            };
                        if missing {
                            trace.approximate = true;
                            return Ok(ProducerState::Absent);
                        }
                        return Ok(match blocked {
                            Outcome::Conflict(ids) => ProducerState::Conflict(ids),
                            _ => ProducerState::Pending,
                        });
                    }
                };
                let Some(key) = key else {
                    return Ok(ProducerState::Absent);
                };
                match self.eval(value, producer.owner, &Locals::new(), trace)? {
                    Outcome::Ready(SemanticValue::Absent) => Ok(ProducerState::Absent),
                    Outcome::Ready(SemanticValue::List(values))
                        if matches!(producer.effect, Effect::Contributions(..)) =>
                    {
                        let mut unique = vec![];
                        for value in values {
                            if !matches!(value, SemanticValue::Absent)
                                && !unique.iter().any(|item| equal_values(item, &value))
                            {
                                unique.push(value);
                            }
                        }
                        Ok(ProducerState::Contributions(key, unique))
                    }
                    Outcome::Ready(_) if matches!(producer.effect, Effect::Contributions(..)) => {
                        Err(Diagnostic::error(
                            "query.argument",
                            "contributeAll expects a list",
                            producer.span.clone(),
                        ))
                    }
                    Outcome::Ready(value) => Ok(ProducerState::Contribution(key, value)),
                    Outcome::Pending => Ok(ProducerState::Pending),
                    Outcome::Conflict(ids) => Ok(ProducerState::Conflict(ids)),
                }
            }
            Effect::Diagnostic {
                severity,
                message,
                target,
                related,
            } => {
                let mut annotations = vec![];
                let span = if let Some(target) = target {
                    match self.eval(target, producer.owner, &Locals::new(), trace)? {
                        Outcome::Ready(SemanticValue::List(values)) => {
                            if values.len() > DIAGNOSTIC_ANNOTATION_LIMIT {
                                return Err(Diagnostic::error(
                                    "query.resource",
                                    "Diagnostic annotation count exceeds the limit of 128",
                                    producer.span.clone(),
                                ));
                            }
                            for value in values {
                                let SemanticValue::Tuple(pair) = value else {
                                    return Err(Diagnostic::error(
                                        "query.diagnostic_target",
                                        "Diagnostic annotations must be (syntax, label) tuples",
                                        producer.span.clone(),
                                    ));
                                };
                                let [syntax, label] = pair.as_slice() else {
                                    return Err(Diagnostic::error("query.diagnostic_target", "Diagnostic annotations must contain exactly syntax and label", producer.span.clone()));
                                };
                                let label =
                                    match label {
                                        SemanticValue::Text(text) => Some(text.clone()),
                                        SemanticValue::Absent => None,
                                        _ => return Err(Diagnostic::error(
                                            "query.diagnostic_target",
                                            "Diagnostic annotation label must be text or absent",
                                            producer.span.clone(),
                                        )),
                                    };
                                if matches!(syntax, SemanticValue::Absent) {
                                    continue;
                                }
                                let span = match syntax {
                                    SemanticValue::Source(source) => Some(source.span.clone()),
                                    SemanticValue::Identity(SemanticIdentity::Occurrence(id)) => {
                                        self.occurrences.get(id).map(|owner| owner.span.clone())
                                    }
                                    _ => None,
                                }
                                .ok_or_else(|| {
                                    Diagnostic::error(
                                        "query.diagnostic_target",
                                        "Diagnostic annotation location must be syntax or absent",
                                        producer.span.clone(),
                                    )
                                })?;
                                annotations
                                    .push(crate::diagnostic::DiagnosticAnnotation { span, label });
                            }
                            let Some(first) = annotations.first() else {
                                return Ok(ProducerState::Absent);
                            };
                            first.span.clone()
                        }
                        Outcome::Ready(SemanticValue::Source(source)) => source.span,
                        Outcome::Ready(SemanticValue::Identity(SemanticIdentity::Occurrence(
                            id,
                        ))) => self
                            .occurrences
                            .get(&id)
                            .map(|owner| owner.span.clone())
                            .unwrap_or_else(|| producer.owner.span.clone()),
                        Outcome::Ready(_) => producer.owner.span.clone(),
                        Outcome::Pending => return Ok(ProducerState::Pending),
                        Outcome::Conflict(ids) => return Ok(ProducerState::Conflict(ids)),
                    }
                } else {
                    producer.owner.span.clone()
                };
                let mut text = String::new();
                for part in message {
                    let fragment = match part {
                        MessagePart::Text(value) => value.clone(),
                        MessagePart::Value(value) => {
                            match self.eval(value, producer.owner, &Locals::new(), trace)? {
                                Outcome::Ready(value) => self.display_value(&value),
                                Outcome::Pending => return Ok(ProducerState::Pending),
                                Outcome::Conflict(ids) => return Ok(ProducerState::Conflict(ids)),
                            }
                        }
                    };
                    if text.len().saturating_add(fragment.len()) > VALUE_BYTE_LIMIT {
                        return Err(Diagnostic::error(
                            "query.resource",
                            "Diagnostic message exceeds the evaluation limit",
                            producer.span.clone(),
                        ));
                    }
                    text.push_str(&fragment);
                }
                let mut diagnostic = Diagnostic::error("query.diagnostic", text, span);
                diagnostic.severity = severity.clone();
                if annotations.is_empty() {
                    diagnostic.secondary.push(producer.span.clone());
                } else {
                    diagnostic.secondary.extend(
                        annotations
                            .iter()
                            .skip(1)
                            .map(|annotation| annotation.span.clone()),
                    );
                    diagnostic.annotations = Box::new(annotations);
                }
                for related in related {
                    match self.eval(related, producer.owner, &Locals::new(), trace)? {
                        Outcome::Ready(SemanticValue::Source(source)) => {
                            if !diagnostic.annotations.is_empty() {
                                diagnostic.annotations.push(
                                    crate::diagnostic::DiagnosticAnnotation {
                                        span: source.span.clone(),
                                        label: None,
                                    },
                                );
                            }
                            diagnostic.secondary.push(source.span)
                        }
                        Outcome::Ready(SemanticValue::Identity(SemanticIdentity::Occurrence(
                            id,
                        ))) => {
                            if let Some(owner) = self.occurrences.get(&id) {
                                if !diagnostic.annotations.is_empty() {
                                    diagnostic.annotations.push(
                                        crate::diagnostic::DiagnosticAnnotation {
                                            span: owner.span.clone(),
                                            label: None,
                                        },
                                    );
                                }
                                diagnostic.secondary.push(owner.span.clone());
                            }
                        }
                        Outcome::Ready(SemanticValue::Absent) => {}
                        Outcome::Ready(_) => {
                            return Err(Diagnostic::error(
                                "query.diagnostic_target",
                                "Related diagnostic location must be syntax or absent",
                                producer.owner.span.clone(),
                            ))
                        }
                        Outcome::Pending => return Ok(ProducerState::Pending),
                        Outcome::Conflict(ids) => return Ok(ProducerState::Conflict(ids)),
                    }
                }
                Ok(ProducerState::Diagnostic(diagnostic))
            }
            Effect::Observe(expr) => {
                match self.eval(expr, producer.owner, &Locals::new(), trace)? {
                    Outcome::Pending => Ok(ProducerState::Pending),
                    Outcome::Conflict(ids) => Ok(ProducerState::Conflict(ids)),
                    Outcome::Ready(_) => Ok(ProducerState::Absent),
                }
            }
        }
    }

    /// Specialize the compiled call graph to discovered producers. Guards are
    /// included even when currently false, so a deferred branch is never lost.
    /// A snapshot memo is collectible after its last potential reader in a pass;
    /// another propagation pass can recompute it from authored producer state.
    fn plan_last_readers(&mut self) {
        let mut last = BTreeMap::new();
        for (id, producer) in self.producers.iter().enumerate() {
            let mut roots = vec![];
            match &producer.effect {
                Effect::Contribution(key, value) | Effect::Contributions(key, value) => {
                    roots.extend([*key, *value]);
                }
                Effect::Observe(value) => roots.push(*value),
                Effect::Diagnostic {
                    message,
                    target,
                    related,
                    ..
                } => {
                    roots.extend(target.iter().chain(related).copied());
                    roots.extend(message.iter().filter_map(|part| match part {
                        MessagePart::Value(value) => Some(*value),
                        _ => None,
                    }));
                }
            }
            for guard in &producer.guards {
                match guard {
                    Guard::If(value, _) => roots.push(*value),
                    Guard::Case { inputs, cases, .. } => {
                        roots.extend(inputs);
                        roots.extend(cases.iter().flat_map(|case| {
                            case.alternatives.iter().flatten().flatten().copied()
                        }));
                    }
                }
            }
            if !self.lifetime_plan.reads_store(&roots) {
                self.store_free_producers.insert(id);
            }
            if !self.image.functions.is_empty() {
                for function in crate::image::query::lifetimes::functions_used(self.image, &roots) {
                    last.insert(function, id);
                }
            }
        }
        self.last_readers.clear();
        for (function, id) in last {
            self.last_readers.entry(id).or_default().insert(function);
        }
    }

    fn collect_after_reader(&self, id: usize) {
        if let Some(functions) = self.last_readers.get(&id) {
            self.function_cache
                .borrow_mut()
                .collect(|entry| entry.snapshot_dependent && functions.contains(&entry.function));
        }
    }

    /// Producer values and refined footprints form an immutable snapshot during
    /// one pass. Retire every answer which could observe it before changing it.
    fn collect_snapshot_memos(&self) {
        self.function_cache
            .borrow_mut()
            .collect(|entry| entry.snapshot_dependent);
    }

    fn propagation_rounds(&self) -> usize {
        (self.producers.len() + 1)
            .saturating_mul(8)
            .max(MIN_PROPAGATION_ROUNDS)
    }

    fn settle(&mut self) -> Vec<Diagnostic> {
        let mut failures = BTreeMap::new();
        for _ in 0..self.propagation_rounds() {
            self.observation_budget.set(self.observed_bytes());
            let states = self
                .producers
                .iter()
                .enumerate()
                .map(|(id, producer)| {
                    if self.retired_evaluations.contains(&id) || self.inputs_unchanged(id) {
                        self.collect_after_reader(id);
                        #[cfg(test)]
                        self.scheduled_skips.set(self.scheduled_skips.get() + 1);
                        return None;
                    }
                    let mut trace = Trace::default();
                    let mut success = true;
                    let state = match self.evaluate_producer(producer, &mut trace) {
                        Ok(state) => {
                            failures.remove(&id);
                            state
                        }
                        Err(error) => {
                            success = false;
                            // A later round may still evaluate it successfully.
                            trace.approximate = true;
                            failures.insert(id, error);
                            ProducerState::Absent
                        }
                    };
                    let observation = success
                        .then(|| self.retain_observation(&trace.reads))
                        .flatten();
                    self.collect_after_reader(id);
                    Some((state, trace, observation))
                })
                .collect::<Vec<_>>();
            self.collect_snapshot_memos();
            let mut changed = false;
            for (id, (producer, update)) in self.producers.iter_mut().zip(states).enumerate() {
                let Some((state, trace, observation)) = update else {
                    continue;
                };
                #[cfg(test)]
                let retirement_enabled = !self.cache_disabled;
                #[cfg(not(test))]
                let retirement_enabled = true;
                if retirement_enabled
                    && self.store_free_producers.contains(&id)
                    && !matches!(state, ProducerState::Pending | ProducerState::Conflict(_))
                {
                    self.retired_evaluations.insert(id);
                }
                if producer.state != state || producer.approximate != trace.approximate {
                    self.producer_versions[id] = self.producer_versions[id].wrapping_add(1);
                }
                self.observations[id] = observation;
                changed |= producer.state != state;
                producer.state = state;
                producer.reads = trace.reads;
                producer.waits = trace.waits;
                producer.diagnostics = trace.diagnostics;
                changed |= producer.approximate != trace.approximate;
                producer.approximate = trace.approximate;
            }
            changed |= self.infer_footprints();
            if !changed {
                return failures.into_values().collect();
            }
        }
        let span = self
            .producers
            .first()
            .map(|producer| producer.owner.span.clone())
            .unwrap_or_default();
        let mut diagnostics = failures.into_values().collect::<Vec<_>>();
        diagnostics.push(Diagnostic::error(
            "query.nonconvergent",
            "Declarative query propagation did not converge",
            span,
        ));
        diagnostics
    }

    /// Diagnostics of the occurrences whose contributions are in use.
    fn sibling_diagnostics(&self, producers: &BTreeSet<usize>) -> Vec<usize> {
        let owners = producers
            .iter()
            .map(|id| self.producers[*id].owner.id)
            .collect::<BTreeSet<_>>();
        self.producers
            .iter()
            .enumerate()
            .filter(|(_, producer)| {
                owners.contains(&producer.owner.id)
                    && matches!(producer.effect, Effect::Diagnostic { .. })
            })
            .map(|(id, _)| id)
            .collect()
    }

    fn hypothetical(
        &self,
        key: &SemanticValue,
        assumptions: &[SemanticValue],
        trace: &mut Trace,
        span: &Span,
        all: bool,
        checked: bool,
    ) -> Result<Outcome, Diagnostic> {
        if self.hypothetical_depth >= 12 {
            return Err(Diagnostic::error(
                "query.hypothetical_cycle",
                "Recursive hypothetical query exceeded the evaluation limit",
                span.clone(),
            ));
        }
        let Some(key) = address(key, span)? else {
            return Ok(Outcome::Ready(SemanticValue::Absent));
        };
        let mut copy = Self {
            image: self.image,
            producers: self.producers.clone(),
            discovered_blocks: self.discovered_blocks.clone(),
            block_orders: self.block_orders.clone(),
            occurrences: self.occurrences.clone(),
            parents: self.parents.clone(),
            terminal_parents: self.terminal_parents.clone(),
            overrides: self.overrides.clone(),
            override_origins: self.override_origins.clone(),
            hypothetical_active: self.hypothetical_active.clone(),
            hypothetical_depth: self.hypothetical_depth + 1,
            source: self.source,
            hypothetical_cache: self.hypothetical_cache.clone(),
            function_cache: RefCell::default(),
            lifetime_plan: self.lifetime_plan.clone(),
            last_readers: self.last_readers.clone(),
            candidate_index: None,
            producer_branches: vec![],
            footprint_inputs: vec![],
            structural_templates: self.structural_templates.clone(),
            producer_versions: vec![0; self.producers.len()],
            observations: vec![None; self.producers.len()],
            observation_budget: std::cell::Cell::new(0),
            #[cfg(test)]
            exact_only: self.exact_only,
            #[cfg(test)]
            scheduled_skips: std::cell::Cell::new(0),
            store_free_producers: self.store_free_producers.clone(),
            retired_evaluations: BTreeSet::new(),
            #[cfg(test)]
            cache_disabled: self.cache_disabled,
            #[cfg(test)]
            lookup_candidates: std::cell::Cell::new(0),
            function_active: RefCell::default(),
            evaluation_depth: std::cell::Cell::new(0),
            function_work: std::cell::Cell::new(0),
            function_cache_bytes: std::cell::Cell::new(0),
        };
        let mut explicit = BTreeSet::new();
        for assumption in assumptions {
            let SemanticValue::Tuple(parts) = assumption else {
                return Err(Diagnostic::error(
                    "query.assumption",
                    "Each assumption is a (key, value) tuple",
                    span.clone(),
                ));
            };
            if !(2..=3).contains(&parts.len()) {
                return Err(Diagnostic::error(
                    "query.assumption",
                    "Each assumption is a (key, value) tuple",
                    span.clone(),
                ));
            }
            let Some(key) = address(&parts[0], span)? else {
                return Err(Diagnostic::error(
                    "query.assumption",
                    "An assumption key cannot be absent",
                    span.clone(),
                ));
            };
            if !explicit.insert(key.clone()) {
                return Err(Diagnostic::error(
                    "query.assumption",
                    "An assumption key appears more than once",
                    span.clone(),
                ));
            }
            copy.override_origins.remove(&key);
            if let Some(origin) = parts.get(2) {
                let origin = match origin {
                    SemanticValue::Source(source) => Some(source.span.clone()),
                    SemanticValue::Identity(SemanticIdentity::Occurrence(id)) => {
                        copy.occurrences.get(id).map(|owner| owner.span.clone())
                    }
                    SemanticValue::Absent => None,
                    _ => {
                        return Err(Diagnostic::error(
                            "query.assumption",
                            "An assumption origin must be syntax or absent",
                            span.clone(),
                        ))
                    }
                };
                if let Some(origin) = origin {
                    copy.override_origins.insert(key.clone(), origin);
                }
            }
            copy.overrides.insert(key, parts[1].clone());
        }
        let memo_key = serde_json::to_string(&(
            key.clone(),
            all,
            checked,
            checked.then_some(span),
            copy.override_origins.iter().collect::<Vec<_>>(),
            copy.overrides.iter().collect::<Vec<_>>(),
        ))
        .map_err(|error| Diagnostic::error("query.assumption", error.to_string(), span.clone()))?;
        if let Some((result, observation)) = self.hypothetical_cache.borrow_mut().get(&memo_key) {
            trace.absorb(observation);
            return Ok(result.clone());
        }
        if !self
            .hypothetical_active
            .borrow_mut()
            .insert(memo_key.clone())
        {
            return Err(Diagnostic::error(
                "query.hypothetical_cycle",
                "A hypothetical query depends on its own result",
                span.clone(),
            ));
        }
        let _active_guard = HypotheticalGuard(self.hypothetical_active.clone(), memo_key.clone());
        for producer in &mut copy.producers {
            producer.state = ProducerState::Pending;
            producer.reads.clear();
            producer.waits.clear();
            producer.diagnostics.clear();
            producer.approximate = false;
            // The caller's footprints describe the caller's facts. An assumption
            // can turn a dynamic key into one they exclude.
            producer.footprint = Pattern::Any;
        }
        copy.infer_footprints();
        // Demand only producers of the requested answer and the producers read
        // while evaluating them. Replaying unrelated hypothetical callers would
        // recursively invoke the same query despite no dependency on its result.
        let mut active = BTreeSet::new();
        let mut dependencies = BTreeMap::new();
        let mut demanded = None;
        let mut failures = BTreeMap::new();
        for _ in 0..copy.propagation_rounds() {
            let mut root_trace = Trace::default();
            copy.lookup(&key, all, false, &mut root_trace);
            let old_count = active.len();
            active.extend(root_trace.producers.iter().copied());
            if checked {
                active.extend(copy.sibling_diagnostics(&active));
            }
            let mut changed = old_count != active.len();
            let mut updates = vec![];
            for id in active.iter().copied() {
                let mut reads = Trace::default();
                let state = match copy.evaluate_producer(&copy.producers[id], &mut reads) {
                    Ok(state) => {
                        failures.remove(&id);
                        state
                    }
                    Err(error) => {
                        reads.approximate = true;
                        failures.insert(id, error);
                        ProducerState::Absent
                    }
                };
                updates.push((id, state, reads));
            }
            copy.collect_snapshot_memos();
            for (id, state, reads) in updates {
                changed |= copy.producers[id].state != state;
                let old_count = active.len();
                active.extend(reads.producers.iter().copied());
                changed |= old_count != active.len();
                dependencies.insert(id, reads.producers);
                copy.producers[id].state = state;
                copy.producers[id].reads = reads.reads;
                copy.producers[id].waits = reads.waits;
                copy.producers[id].diagnostics = reads.diagnostics;
                changed |= copy.producers[id].approximate != reads.approximate;
                copy.producers[id].approximate = reads.approximate;
            }
            changed |= copy.infer_footprints();
            // The answer waits for a key that is still unknown, so what decides
            // that key is demanded as well.
            let old_count = active.len();
            for id in active.clone() {
                active.extend(copy.footprint_inputs[id].iter().copied());
            }
            changed |= old_count != active.len();
            if !changed {
                demanded = Some(root_trace.producers);
                break;
            }
        }
        let Some(mut demanded) = demanded else {
            return Err(Diagnostic::error(
                "query.nonconvergent",
                "Hypothetical query propagation did not converge",
                span.clone(),
            ));
        };
        // Early rounds also demanded producers whose key was still unknown. Only
        // those the settled answer depends on may fail or annotate it. What a
        // settled producer writes no longer depends on what decided its key.
        loop {
            let mut next = BTreeSet::new();
            for id in &demanded {
                next.extend(&dependencies[id]);
                if !copy.producers[*id].is_settled() {
                    next.extend(&copy.footprint_inputs[*id]);
                }
            }
            if checked {
                next.extend(copy.sibling_diagnostics(&demanded));
            }
            let old_count = demanded.len();
            demanded.extend(next);
            if demanded.len() == old_count {
                break;
            }
        }
        if let Some((_, error)) = failures.into_iter().find(|(id, _)| demanded.contains(id)) {
            return Err(error);
        }
        let mut answer_trace = Trace::default();
        let result = copy.lookup(&key, all, false, &mut answer_trace);
        let mut receipts = vec![];
        if checked && matches!(result, Outcome::Ready(_)) {
            for id in &demanded {
                for leaf in copy.producers[*id].state.leaves() {
                    if let ProducerState::Diagnostic(diagnostic) = leaf {
                        let mut diagnostic = diagnostic.clone();
                        diagnostic.secondary.push(*diagnostic.primary.clone());
                        let mut keys = copy.producers[*id].reads.clone();
                        let mut seen = BTreeSet::new();
                        let mut origins = vec![];
                        while let Some(key) = keys.pop_first() {
                            if !seen.insert(key.clone()) {
                                continue;
                            }
                            if let Some(origin) = copy.override_origins.get(&key) {
                                if !origins.contains(origin) {
                                    origins.push(origin.clone());
                                }
                            } else {
                                for producer in &copy.producers {
                                    if producer.footprint.matches(&key) {
                                        keys.extend(producer.reads.clone());
                                    }
                                }
                            }
                        }
                        *diagnostic.primary = if origins.len() == 1 {
                            origins.remove(0)
                        } else {
                            span.clone()
                        };
                        if !receipts.contains(&diagnostic) {
                            receipts.push(diagnostic);
                        }
                    }
                }
                receipts.extend(copy.producers[*id].diagnostics.clone());
            }
            trace.diagnostics.extend(receipts.clone());
        }
        // Dependencies on shared reads remain visible to the caller. All writes
        // and diagnostic contributions live only in the isolated calculation.
        let mut shared_reads = BTreeSet::new();
        for producer in demanded.iter().map(|id| &copy.producers[*id]) {
            shared_reads.extend(
                producer
                    .reads
                    .iter()
                    .filter(|key| !copy.overrides.contains_key(*key))
                    .cloned(),
            );
            trace.reads.extend(
                producer
                    .reads
                    .iter()
                    .filter(|key| !copy.overrides.contains_key(*key))
                    .cloned(),
            );
        }
        answer_trace.reads.extend(shared_reads);
        answer_trace.diagnostics = receipts;
        trace.absorb(&answer_trace);
        if matches!(result, Outcome::Ready(_)) {
            // Refusing to retain an oversized memo must not reject a valid query.
            let cost = function_serialized_cost(
                &(&result, &answer_trace),
                FUNCTION_ALLOCATION_LIMIT,
                span,
            )
            .unwrap_or(usize::MAX);
            #[cfg(test)]
            let retain = !self.cache_disabled;
            #[cfg(not(test))]
            let retain = true;
            if retain {
                self.hypothetical_cache.borrow_mut().insert(
                    memo_key,
                    (result.clone(), answer_trace),
                    cost.saturating_mul(4),
                );
            }
        }
        Ok(result)
    }
}

pub(super) fn execute(
    language: &CompiledLanguage,
    occurrences: &[Occurrence],
    graph: &mut SemanticGraph,
    diagnostics: &mut Vec<Diagnostic>,
    source: &str,
) {
    let fallback;
    let image = if let Some(image) = &language.image {
        &image.queries
    } else {
        fallback = match QueryImage::compile(language) {
            Ok(image) => image,
            Err(error) => {
                diagnostics.push(error);
                return;
            }
        };
        &fallback
    };
    if image.groups.is_empty() {
        return;
    }
    let ranks = match super::scheduler::query_group_ranks(language, occurrences) {
        Ok(ranks) => ranks,
        Err(errors) => {
            diagnostics.extend(errors);
            return;
        }
    };
    let mut engine = Engine::new(language, image, occurrences, source, &ranks);
    diagnostics.extend(engine.settle());
    // All engine evaluation has ended. Move exported roots into the public
    // graph instead of cloning a second full attachment store during teardown.
    for id in 0..engine.producers.len() {
        let state = std::mem::replace(&mut engine.producers[id].state, ProducerState::Absent);
        let producer = &engine.producers[id];
        if !matches!(state, ProducerState::Pending | ProducerState::Conflict(_)) {
            for diagnostic in &producer.diagnostics {
                if !diagnostics.contains(diagnostic) {
                    diagnostics.push(diagnostic.clone());
                }
            }
        }
        let leaves = match state {
            ProducerState::Many(states) => states,
            state => vec![state],
        };
        let mut state = "absent";
        for leaf in leaves {
            let leaf_state = match leaf {
                ProducerState::Contribution(key, value) => {
                    if !graph.query_entries.iter().any(|entry| {
                        entry.producer == id
                            && entry.key == key
                            && equal_values(&entry.value, &value)
                    }) {
                        graph.query_entries.push(QueryEntry {
                            key,
                            value,
                            producer: id,
                            span: producer.owner.span.clone(),
                        });
                    }
                    "present"
                }
                ProducerState::Contributions(key, values) => {
                    for value in values {
                        if graph.query_entries.iter().any(|entry| {
                            entry.producer == id
                                && entry.key == key
                                && equal_values(&entry.value, &value)
                        }) {
                            continue;
                        }
                        graph.query_entries.push(QueryEntry {
                            key: key.clone(),
                            value,
                            producer: id,
                            span: producer.owner.span.clone(),
                        });
                    }
                    "present"
                }
                ProducerState::Diagnostic(diagnostic) => {
                    if !diagnostics.contains(&diagnostic) {
                        diagnostics.push(diagnostic);
                    }
                    "present"
                }
                ProducerState::Absent => "absent",
                ProducerState::Pending => {
                    let mut diagnostic = Diagnostic::error(
                        "query.cycle",
                        "A declarative query cannot settle its dependencies",
                        producer.owner.span.clone(),
                    );
                    diagnostic.secondary = producer
                        .waits
                        .iter()
                        .filter_map(|id| engine.producers.get(*id))
                        .map(|producer| producer.owner.span.clone())
                        .collect();
                    diagnostics.push(diagnostic);
                    "pending"
                }
                ProducerState::Conflict(ids) => {
                    let mut diagnostic = Diagnostic::error(
                        "query.conflict",
                        "A query has multiple contributions and cannot select one value",
                        producer.owner.span.clone(),
                    );
                    diagnostic.secondary = ids
                        .iter()
                        .filter_map(|id| engine.producers.get(*id))
                        .map(|producer| producer.owner.span.clone())
                        .collect();
                    diagnostics.push(diagnostic);
                    "conflict"
                }
                ProducerState::Many(_) => unreachable!("producer states are flattened"),
            };
            if leaf_state == "pending"
                || (leaf_state == "conflict" && state != "pending")
                || (leaf_state == "present" && state == "absent")
            {
                state = leaf_state;
            }
        }
        graph.query_dependencies.push(QueryDependency {
            producer: id,
            state: state.into(),
            reads: producer.reads.iter().cloned().collect(),
            waits_for: producer.waits.iter().copied().collect(),
        });
    }
}

/// Count normalized operation payloads before the compiler clones them. The
/// explicit stack includes nested action expressions and invocation blocks.
pub(crate) fn action_node_count(actions: &[QueryAction], limit: usize) -> Option<usize> {
    enum Node<'a> {
        Action(&'a QueryAction),
        Expression(&'a QueryExpr),
        Message(&'a QueryMessagePart),
    }
    let mut pending: Vec<_> = actions.iter().map(Node::Action).collect();
    let mut count = 0usize;
    while let Some(node) = pending.pop() {
        count = count.checked_add(1)?;
        if count > limit {
            return None;
        }
        match node {
            Node::Action(action) => match action {
                QueryAction::Call { args, .. } => pending.extend(args.iter().map(Node::Expression)),
                QueryAction::If {
                    condition,
                    then_actions,
                    else_actions,
                    ..
                } => {
                    pending.push(Node::Expression(condition));
                    pending.extend(then_actions.iter().chain(else_actions).map(Node::Action));
                }
                QueryAction::Match { inputs, cases, .. } => {
                    pending.extend(inputs.iter().map(Node::Expression));
                    for case in cases {
                        pending.extend(
                            case.alternatives
                                .iter()
                                .flatten()
                                .flatten()
                                .map(Node::Expression),
                        );
                        pending.extend(case.actions.iter().map(Node::Action));
                    }
                }
                QueryAction::Emit {
                    message,
                    target,
                    related,
                    ..
                } => {
                    pending.extend(message.iter().map(Node::Message));
                    pending.extend(target.iter().chain(related).map(Node::Expression));
                }
            },
            Node::Expression(expression) => match expression {
                QueryExpr::Block {
                    actions, result, ..
                } => {
                    pending.extend(actions.iter().map(Node::Action));
                    pending.push(Node::Expression(result));
                }
                QueryExpr::Call { args, .. }
                | QueryExpr::Invoke { args, .. }
                | QueryExpr::Tuple(args)
                | QueryExpr::List(args) => {
                    pending.extend(args.iter().map(Node::Expression));
                }
                QueryExpr::Match { inputs, cases } => {
                    pending.extend(inputs.iter().map(Node::Expression));
                    for case in cases {
                        pending.push(Node::Expression(&case.value));
                        pending.extend(
                            case.alternatives
                                .iter()
                                .flatten()
                                .flatten()
                                .map(Node::Expression),
                        );
                    }
                }
                QueryExpr::Not(value)
                | QueryExpr::Index { value, .. }
                | QueryExpr::Lambda { body: value, .. }
                | QueryExpr::BindingValue { result: value, .. } => {
                    pending.push(Node::Expression(value))
                }
                _ => {}
            },
            Node::Message(QueryMessagePart::Value(value)) => pending.push(Node::Expression(value)),
            Node::Message(QueryMessagePart::Text(_)) => {}
        }
    }
    Some(count)
}

pub(crate) fn validate_groups(
    groups: &[QueryGroup],
    captures: &BTreeSet<String>,
    version: u32,
) -> Result<(), Diagnostic> {
    struct Validator<'a> {
        captures: &'a BTreeSet<String>,
        version: u32,
        blocks: BTreeMap<String, (Vec<QueryAction>, QueryExpr)>,
        bindings: BTreeMap<String, Span>,
    }
    fn arity(name: &str) -> Option<usize> {
        if !name.starts_with("std/query#") && !name.starts_with("core/query#") {
            return None;
        }
        match primitive(name) {
            "get" | "getEarlier" | "getAll" | "ancestors" | "children" | "text" | "isPresent"
            | "hasMultiple" | "first" | "last" | "tail" | "facts" | "concat" | "unique"
            | "keys" | "values" | "alternatives" | "flatten" | "isList" | "length" => Some(1),
            "contribute"
            | "contributeAll"
            | "find"
            | "map"
            | "every"
            | "equal"
            | "hypothetical"
            | "hypotheticalAll"
            | "hypotheticalChecked"
            | "filter"
            | "contains"
            | "isSubset"
            | "lookup"
            | "zip" => Some(2),
            "choose" => Some(3),
            _ => None,
        }
    }
    impl Validator<'_> {
        fn bad(span: &Span, message: impl Into<String>) -> Diagnostic {
            Diagnostic::error("yl.artifact", message, span.clone())
        }
        fn primitive(&self, name: &str, count: usize, span: &Span) -> Result<(), Diagnostic> {
            if name.starts_with("core/query#") && self.version < 5 {
                return Err(Self::bad(
                    span,
                    "Core query primitives require artifact version 5",
                ));
            }
            if self.version < 4
                && matches!(
                    primitive(name),
                    "getEarlier"
                        | "filter"
                        | "choose"
                        | "values"
                        | "alternatives"
                        | "flatten"
                        | "last"
                        | "tail"
                        | "isList"
                        | "hypotheticalAll"
                        | "hypotheticalChecked"
                )
            {
                return Err(Self::bad(
                    span,
                    "These query primitives require artifact version 4",
                ));
            }
            if arity(name) != Some(count) {
                return Err(Self::bad(span, "Invalid query primitive or argument count"));
            }
            Ok(())
        }
        fn expr(
            &mut self,
            value: &QueryExpr,
            locals: &BTreeSet<String>,
            span: &Span,
            depth: usize,
        ) -> Result<(), Diagnostic> {
            if depth > 128 {
                return Err(Self::bad(span, "Query nesting exceeds the resource limit"));
            }
            match value {
                QueryExpr::BindingValue { invocation, result } => {
                    if self.version < 5 || invocation.is_empty() {
                        return Err(Self::bad(
                            span,
                            "A binding value requires a version 5 invocation identity",
                        ));
                    }
                    self.bindings.insert(invocation.clone(), span.clone());
                    self.expr(result, locals, span, depth + 1)
                }
                QueryExpr::Block {
                    invocation,
                    actions,
                    result,
                } => {
                    if self.version < 5 {
                        return Err(Self::bad(
                            span,
                            "Operation result blocks require artifact version 5",
                        ));
                    }
                    if invocation.is_empty() {
                        return Err(Self::bad(
                            span,
                            "An operation result needs an invocation identity",
                        ));
                    }
                    if !locals.is_empty() {
                        return Err(Self::bad(
                            span,
                            "Effectful operations are not supported inside query callbacks",
                        ));
                    }
                    if let Some((previous_actions, previous_result)) = self.blocks.get(invocation) {
                        if previous_actions != actions || previous_result != result.as_ref() {
                            return Err(Self::bad(
                                span,
                                "An invocation identity has conflicting definitions",
                            ));
                        }
                    } else {
                        self.blocks.insert(
                            invocation.clone(),
                            (actions.clone(), result.as_ref().clone()),
                        );
                    }
                    self.actions(actions, depth + 1)?;
                    self.expr(result, locals, span, depth + 1)
                }
                QueryExpr::Capture(name)
                    if !self
                        .captures
                        .contains(name.split('.').next().unwrap_or(name)) =>
                {
                    Err(Self::bad(
                        span,
                        format!("Query references unavailable capture {name}"),
                    ))
                }
                QueryExpr::Local(name) if !locals.contains(name) => Err(Self::bad(
                    span,
                    format!("Unbound query callback parameter {name}"),
                )),
                QueryExpr::Invoke { args, .. } => {
                    for arg in args {
                        self.expr(arg, locals, span, depth + 1)?;
                    }
                    Ok(())
                }
                QueryExpr::Match { inputs, cases } => {
                    if inputs.is_empty() || cases.is_empty() {
                        return Err(Self::bad(span, "A value match needs inputs and cases"));
                    }
                    for input in inputs {
                        self.expr(input, locals, span, depth + 1)?;
                    }
                    for case in cases {
                        if case.alternatives.is_empty() {
                            return Err(Self::bad(span, "A value match case needs patterns"));
                        }
                        for patterns in &case.alternatives {
                            if patterns.len() != inputs.len() {
                                return Err(Self::bad(
                                    span,
                                    "Match tuple arity differs from its inputs",
                                ));
                            }
                            for pattern in patterns.iter().flatten() {
                                self.expr(pattern, locals, span, depth + 1)?;
                            }
                        }
                        self.expr(&case.value, locals, span, depth + 1)?;
                    }
                    Ok(())
                }
                QueryExpr::Call { name, args } => {
                    self.primitive(name, args.len(), span)?;
                    if matches!(primitive(name), "contribute" | "contributeAll") {
                        return Err(Self::bad(span, "Contributions must be query actions"));
                    }
                    for (index, arg) in args.iter().enumerate() {
                        if matches!(primitive(name), "find" | "map" | "every" | "filter")
                            && index == 1
                        {
                            let QueryExpr::Lambda { parameter, body } = arg else {
                                return Err(Self::bad(
                                    span,
                                    "Query iteration needs an expression callback",
                                ));
                            };
                            let mut locals = locals.clone();
                            locals.insert(parameter.clone());
                            self.expr(body, &locals, span, depth + 1)?;
                        } else {
                            self.expr(arg, locals, span, depth + 1)?;
                        }
                    }
                    Ok(())
                }
                QueryExpr::Lambda { .. } => Err(Self::bad(
                    span,
                    "A callback is only valid as an iteration argument",
                )),
                QueryExpr::Tuple(values) | QueryExpr::List(values) => {
                    for value in values {
                        self.expr(value, locals, span, depth + 1)?;
                    }
                    Ok(())
                }
                QueryExpr::Index { value, index } => {
                    if self.version < 5 {
                        return Err(Self::bad(
                            span,
                            "Positional indexing requires normalized version 5",
                        ));
                    }
                    if u32::try_from(*index).is_err() {
                        return Err(Self::bad(
                            span,
                            "Positional index exceeds the supported range",
                        ));
                    }
                    self.expr(value, locals, span, depth + 1)
                }
                QueryExpr::Not(value) => self.expr(value, locals, span, depth + 1),
                _ => Ok(()),
            }
        }
        fn actions(&mut self, values: &[QueryAction], depth: usize) -> Result<(), Diagnostic> {
            if depth > 128 {
                return Err(Self::bad(
                    &Span::default(),
                    "Query action nesting exceeds the resource limit",
                ));
            }
            let locals = BTreeSet::new();
            for action in values {
                match action {
                    QueryAction::Call { name, args, span } => {
                        self.primitive(name, args.len(), span)?;
                        for arg in args {
                            self.expr(arg, &locals, span, depth + 1)?;
                        }
                    }
                    QueryAction::If {
                        condition,
                        then_actions,
                        else_actions,
                        span,
                    } => {
                        self.expr(condition, &locals, span, depth + 1)?;
                        self.actions(then_actions, depth + 1)?;
                        self.actions(else_actions, depth + 1)?;
                    }
                    QueryAction::Match {
                        inputs,
                        cases,
                        span,
                    } => {
                        for input in inputs {
                            self.expr(input, &locals, span, depth + 1)?;
                        }
                        if inputs.is_empty()
                            || !cases.last().is_some_and(|case| {
                                case.alternatives
                                    .iter()
                                    .any(|alternative| alternative.iter().all(Option::is_none))
                            })
                        {
                            return Err(Self::bad(
                                span,
                                "A query match needs a final wildcard case",
                            ));
                        }
                        for (index, case) in cases.iter().enumerate() {
                            for alternative in &case.alternatives {
                                if alternative.len() != inputs.len()
                                    || (index + 1 != cases.len()
                                        && alternative.iter().all(Option::is_none))
                                {
                                    return Err(Self::bad(
                                        span,
                                        "Invalid query match pattern arity or wildcard order",
                                    ));
                                }
                                for pattern in alternative.iter().flatten() {
                                    self.expr(pattern, &locals, span, depth + 1)?;
                                }
                            }
                            self.actions(&case.actions, depth + 1)?;
                        }
                    }
                    QueryAction::Emit {
                        message,
                        target,
                        related,
                        span,
                        ..
                    } => {
                        if self.version < 4 && !related.is_empty() {
                            return Err(Self::bad(
                                span,
                                "Related diagnostic sources require artifact version 4",
                            ));
                        }
                        for part in message {
                            if let QueryMessagePart::Value(value) = part {
                                self.expr(value, &locals, span, depth + 1)?;
                            }
                        }
                        for value in target.iter().chain(related) {
                            self.expr(value, &locals, span, depth + 1)?;
                        }
                    }
                }
            }
            Ok(())
        }
    }
    let mut validator = Validator {
        captures,
        version,
        blocks: BTreeMap::new(),
        bindings: BTreeMap::new(),
    };
    for group in groups {
        validator.actions(&group.actions, 0)?;
    }
    for (invocation, span) in &validator.bindings {
        if !validator.blocks.contains_key(invocation) {
            return Err(Validator::bad(
                span,
                "A binding value has no defining invocation",
            ));
        }
    }
    Ok(())
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub enum QueryExpr {
    SelfValue,
    Capture(String),
    Local(String),
    Tuple(Vec<QueryExpr>),
    List(Vec<QueryExpr>),
    Index {
        value: Box<QueryExpr>,
        index: usize,
    },
    Invoke {
        name: String,
        args: Vec<QueryExpr>,
    },
    Match {
        inputs: Vec<QueryExpr>,
        cases: Vec<QueryValueCase>,
    },
    BindingValue {
        invocation: String,
        result: Box<QueryExpr>,
    },
    Block {
        invocation: String,
        actions: Vec<QueryAction>,
        result: Box<QueryExpr>,
    },
    Call {
        name: String,
        args: Vec<QueryExpr>,
    },
    Lambda {
        parameter: String,
        body: Box<QueryExpr>,
    },
    Bool(bool),
    Text(String),
    Symbol(String),
    Absent,
    Not(Box<QueryExpr>),
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct QueryValueCase {
    pub alternatives: Vec<Vec<Option<QueryExpr>>>,
    pub value: QueryExpr,
}

#[derive(Clone, Debug, PartialEq)]
pub struct QueryFunction {
    pub parameters: Vec<String>,
    pub body: QueryExpr,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct QueryGroup {
    pub name: Option<String>,
    pub actions: Vec<QueryAction>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub enum QueryMessagePart {
    Text(String),
    Value(QueryExpr),
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub enum QueryAction {
    Call {
        name: String,
        args: Vec<QueryExpr>,
        span: Span,
    },
    If {
        condition: QueryExpr,
        then_actions: Vec<QueryAction>,
        else_actions: Vec<QueryAction>,
        span: Span,
    },
    Match {
        inputs: Vec<QueryExpr>,
        cases: Vec<QueryCase>,
        span: Span,
    },
    Emit {
        severity: crate::diagnostic::Severity,
        message: Vec<QueryMessagePart>,
        span: Span,
        target: Option<QueryExpr>,
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        related: Vec<QueryExpr>,
    },
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct QueryCase {
    pub alternatives: Vec<Vec<Option<QueryExpr>>>,
    pub actions: Vec<QueryAction>,
    pub span: Span,
}

#[cfg(test)]
mod validation_tests {
    use super::*;

    #[test]
    fn positional_index_validates_its_operand_and_wire_range() {
        let index = |value, index| QueryExpr::Index {
            value: Box::new(value),
            index,
        };
        assert!(validate(index(QueryExpr::Tuple(vec![]), 0), 5).is_ok());
        assert!(validate(index(QueryExpr::Tuple(vec![]), 0), 4).is_err());
        assert!(validate(index(QueryExpr::Capture("missing".into()), 0), 5).is_err());
        if usize::BITS > 32 {
            assert!(validate(index(QueryExpr::Tuple(vec![]), u32::MAX as usize + 1), 5).is_err());
        }
    }

    #[test]
    fn binding_reads_require_a_declared_invocation_context() {
        let read = QueryExpr::BindingValue {
            invocation: "binding".into(),
            result: Box::new(QueryExpr::Bool(true)),
        };
        assert!(validate(read.clone(), 5).is_err());
        assert!(validate(
            QueryExpr::Tuple(vec![read, block("binding", QueryExpr::Bool(true))]),
            5
        )
        .is_ok());
    }

    #[test]
    fn copy_budget_counts_payloads_inside_nested_action_blocks() {
        let actions = vec![QueryAction::Call {
            name: "core/query#contribute".into(),
            args: vec![
                QueryExpr::Text("key".into()),
                QueryExpr::Block {
                    invocation: "nested".into(),
                    actions: vec![QueryAction::Call {
                        name: "core/query#contribute".into(),
                        args: vec![QueryExpr::List(vec![QueryExpr::Bool(true); 32])],
                        span: Span::default(),
                    }],
                    result: Box::new(QueryExpr::Absent),
                },
            ],
            span: Span::default(),
        }];
        let count = action_node_count(&actions, usize::MAX).unwrap();
        assert_eq!(count, 38);
        assert_eq!(action_node_count(&actions, count), Some(count));
        assert_eq!(action_node_count(&actions, count - 1), None);
    }

    fn block(invocation: &str, result: QueryExpr) -> QueryExpr {
        QueryExpr::Block {
            invocation: invocation.into(),
            actions: vec![],
            result: Box::new(result),
        }
    }

    fn validate(expression: QueryExpr, version: u32) -> Result<(), Diagnostic> {
        validate_groups(
            &[QueryGroup {
                name: None,
                actions: vec![QueryAction::Call {
                    name: if version < 5 {
                        "std/query#first"
                    } else {
                        "core/query#first"
                    }
                    .into(),
                    args: vec![QueryExpr::List(vec![expression])],
                    span: Span::default(),
                }],
                span: Span::default(),
            }],
            &BTreeSet::new(),
            version,
        )
    }

    #[test]
    fn result_blocks_require_version_five() {
        assert!(validate(block("call", QueryExpr::Absent), 4).is_err());
        assert!(validate(block("call", QueryExpr::Absent), 5).is_ok());
    }

    #[test]
    fn repeated_bindings_must_describe_the_same_invocation() {
        let first = block("call", QueryExpr::Bool(true));
        assert!(validate(QueryExpr::Tuple(vec![first.clone(), first.clone()]), 5).is_ok());
        assert!(validate(
            QueryExpr::Tuple(vec![first, block("call", QueryExpr::Bool(false))]),
            5
        )
        .is_err());
    }

    #[test]
    fn result_block_actions_are_validated() {
        let expression = QueryExpr::Block {
            invocation: "call".into(),
            actions: vec![QueryAction::Call {
                name: "core/query#contribute".into(),
                args: vec![
                    QueryExpr::Capture("unavailable".into()),
                    QueryExpr::Bool(true),
                ],
                span: Span::default(),
            }],
            result: Box::new(QueryExpr::Absent),
        };
        assert!(validate(expression, 5).is_err());
    }

    #[test]
    fn callbacks_cannot_hide_operation_effects() {
        let expression = QueryExpr::Call {
            name: "core/query#map".into(),
            args: vec![
                QueryExpr::List(vec![]),
                QueryExpr::Lambda {
                    parameter: "item".into(),
                    body: Box::new(block("call", QueryExpr::Local("item".into()))),
                },
            ],
        };
        assert!(validate(expression, 5).is_err());
    }

    #[test]
    fn nested_blocks_cannot_reset_the_depth_budget() {
        let expression = (0..130).fold(QueryExpr::Absent, |result, index| {
            block(&index.to_string(), result)
        });
        assert!(validate(expression, 5).is_err());
    }
}

#[cfg(test)]
#[path = "queries/lifetime_tests.rs"]
mod lifetime_tests;
