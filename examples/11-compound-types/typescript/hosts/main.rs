//! Check the authored TypeScript capstone through the standard project runner.
fn main() -> std::process::ExitCode {
    your_language::project::run_example(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/examples/11-compound-types/typescript/yl.json"
    ))
}
