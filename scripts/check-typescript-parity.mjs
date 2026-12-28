// Differential acceptance checks. TypeScript is an optional development oracle;
// it is never used by the authored YL checker or required at runtime.
import { readFileSync, readdirSync, mkdirSync, writeFileSync } from 'node:fs'
import { resolve, basename } from 'node:path'
import { spawnSync } from 'node:child_process'

const root = resolve('examples/11-compound-types/typescript')
const output = resolve('target/typescript-parity')
const fixtureNames = readdirSync(resolve(root, 'programs')).filter(name => name.endsWith('.txt')).sort()
mkdirSync(output, { recursive: true })
const executable = process.platform === 'win32' ? 'target/debug/yl.exe' : 'target/debug/yl'
const oracle = resolve(process.env.TYPESCRIPT_TSC || 'target/typescript-oracle/node_modules/typescript/bin/tsc')
function run(command, args, timeout = 90_000, env = process.env) {
  const result = spawnSync(command, args, { encoding: 'utf8', timeout, windowsHide: true, env })
  if (result.error) throw result.error
  if (result.signal) throw new Error(`${command} terminated by ${result.signal}`)
  return result
}
const artifact = resolve(output, 'typescript.ylc')
const compiled = run(executable, ['compile', resolve(root, 'definition/language.yl'), '-o', artifact], 300_000)
if (compiled.status !== 0) throw new Error(compiled.stderr || compiled.stdout)
// Load the source-free artifact once through the public API. Repeated CLI
// reloads are expensive for this deliberately broad authored grammar.
const ylReport = resolve(output, 'yl-results.json')
const checked = run('cargo', ['test', '--test', 'typescript_capstone', 'fixtures_are_checked_semantically_after_source_free_reload', '--', '--exact'], 1_800_000, {
  ...process.env, YL_TYPESCRIPT_ARTIFACT: artifact, YL_TYPESCRIPT_REPORT: ylReport,
})
if (checked.status !== 0) throw new Error(checked.stderr || checked.stdout)
const ylCases = new Map(JSON.parse(readFileSync(ylReport, 'utf8')).map(item => [item.name, item]))
const version = run(process.execPath, [oracle, '--version'])
if (version.status !== 0) throw new Error(`Install the oracle first:\nnpm install --prefix target/typescript-oracle --no-save --package-lock=false typescript@7.0.2\n${version.stderr}`)
const cases = []
// A lexical restriction is tested explicitly; all type-error fixtures must
// reach authored semantics rather than pass through an unimplemented grammar.
const syntaxErrors = new Set(['invalid-types-reserved-name.txt'])
for (const name of fixtureNames) {
  const file = resolve(root, 'programs', name)
  const source = readFileSync(file, 'utf8')
  const oracleFile = resolve(output, basename(name, '.txt') + '.ts')
  writeFileSync(oracleFile, source)
  const yl = ylCases.get(name)
  if (!yl) throw new Error(`Missing YL result for ${name}`)
  const diagnostics = yl.diagnostics
  const ts = run(process.execPath, [oracle, '--strict', '--noEmit', '--target', 'ES2022', '--lib', 'ES2022', '--module', 'ESNext', '--ignoreConfig', '--pretty', 'false', oracleFile])
  const expected = !name.startsWith('invalid-')
  const actual = yl.accepted
  const reference = ts.status === 0
  const parsed = diagnostics.every(item => item.code === 'query.diagnostic' || (syntaxErrors.has(name) && item.code.startsWith('parse.')))
  const success = actual === expected && reference === expected && parsed
  cases.push({ name, expected, yl: actual, typescript: reference, parsed, success, diagnostics, oracleDiagnostics: ts.stdout + ts.stderr })
  console.log(`${success ? 'PASS' : 'FAIL'} ${name}: YL=${actual ? 'accept' : 'reject'} TS=${reference ? 'accept' : 'reject'}${parsed ? '' : ' (parser/query failure)'}`)
}
const report = { oracle: version.stdout.trim(), cases: cases.length, passed: cases.filter(item => item.success).length, results: cases }
writeFileSync(resolve(output, 'report.json'), JSON.stringify(report, null, 2) + '\n')
console.log(`${report.passed}/${report.cases} acceptance checks agree with ${report.oracle}`)
process.exitCode = cases.every(item => item.success) ? 0 : 1
