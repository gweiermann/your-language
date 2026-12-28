// Pure descriptor policy checked against the independently installed TypeScript oracle.
// Run after cargo build; install the optional oracle under target/typescript-oracle.
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { spawnSync } from 'node:child_process'

const output = resolve('target/typescript-type-model')
mkdirSync(output, { recursive: true })
const executable = process.platform === 'win32' ? 'target/debug/yl.exe' : 'target/debug/yl'
const oracle = resolve(process.env.TYPESCRIPT_TSC || 'target/typescript-oracle/node_modules/typescript/bin/tsc')
const primitive = (ts, yl = `${ts}Type()`) => ({ ts, yl })
const types = [
  ...['any', 'unknown', 'never', 'number', 'string', 'boolean', 'bigint', 'symbol', 'null', 'undefined', 'void', 'object'].map(ts => primitive(ts)),
  primitive('1', 'literalType(numberType(), "1")'),
  primitive('2', 'literalType(numberType(), "2")'),
  primitive('"a"', 'literalType(stringType(), "a")'),
  primitive('true', 'literalType(booleanType(), "true")'),
  primitive('number|string', 'unionType([numberType(),stringType()])'),
  primitive('number|undefined', 'unionType([numberType(),undefinedType()])'),
  primitive('{}', 'structType([])'),
  primitive('{a:number}', 'structType([("a",numberType())])'),
  primitive('{a:number,b:string}', 'structType([("a",numberType()),("b",stringType())])'),
  primitive('{a?:number}', 'structType([fieldType("a",numberType(),true)])'),
  primitive('{b?:string}', 'structType([fieldType("b",stringType(),true)])'),
  primitive('{a:undefined}', 'structType([("a",undefinedType())])'),
  primitive('{readonly a:number}', 'readonlyType(structType([("a",numberType())]))'),
  primitive('number[]', 'listType(numberType())'),
  primitive('(number|string)[]', 'listType(unionType([numberType(),stringType()]))'),
  primitive('readonly number[]', 'readonlyType(listType(numberType()))'),
  primitive('[number]', 'tupleType([numberType()])'),
  primitive('[number,string?]', 'tupleType([numberType(),tupleElementSpec(stringType(),true)])'),
  primitive('[number,...string[]]', 'tupleType([numberType(),tupleElementSpec(listType(stringType()),false,true)])'),
  primitive('readonly [number]', 'readonlyType(tupleType([numberType()]))'),
  primitive('Record<string,number>', 'recordType(stringType(),numberType())'),
  primitive('Record<number,number>', 'recordType(numberType(),numberType())'),
  primitive('Record<string,string>', 'recordType(stringType(),stringType())'),
  primitive('Record<number,string>', 'recordType(numberType(),stringType())'),
  primitive('Record<symbol,number>', 'recordType(symbolType(),numberType())'),
  primitive('() => number', 'functionType([],numberType())'),
  primitive('(a:number) => number', 'functionType([parameterSpec(numberType())],numberType())'),
  primitive('(a:number|string) => number', 'functionType([parameterSpec(unionType([numberType(),stringType()]))],numberType())'),
  primitive('(a?:number) => number', 'functionType([parameterSpec(unionType([numberType(),undefinedType()]),true)],numberType())'),
  primitive('(...a:number[]) => number', 'functionType([parameterSpec(listType(numberType()),false,true)],numberType())'),
  primitive('(a:number) => void', 'functionType([parameterSpec(numberType())],voidType())'),
  primitive('Promise<number>', 'promiseType(numberType())'),
  primitive('Promise<number|string>', 'promiseType(unionType([numberType(),stringType()]))'),
  primitive('new (a:number) => {a:number}', 'constructorType([parameterSpec(numberType())],structType([("a",numberType())]))'),
  primitive('{0:number}', 'structType([fieldType("0",numberType(),false,false,numberType())])'),
  primitive('{"0":number}', 'structType([fieldType("0",numberType(),false,false,stringType(),true)])'),
  primitive('{[key:string]:number}', 'recordType(unionType([stringType(),numberType()]),numberType())'),
  primitive('Partial<Record<string,number>>', 'partialType(recordType(stringType(),numberType()))'),
  primitive('Partial<[number,string]>', 'partialType(tupleType([numberType(),stringType()]))'),
  primitive('Required<{a?:number}>', 'requiredType(structType([fieldType("a",numberType(),true)]))'),
  primitive('Readonly<[number,string]>', 'readonlyType(tupleType([numberType(),stringType()]))'),
  primitive('{a:number}&{b:string}', 'intersectionType([structType([("a",numberType())]),structType([("b",stringType())])])'),
  primitive('((a:number)=>number)&((a:string)=>string)', 'intersectionType([functionType([parameterSpec(numberType())],numberType()),functionType([parameterSpec(stringType())],stringType())])'),
  primitive('FirstEnum', 'enumType("FirstEnum",[enumMemberType("FirstEnum",numberType(),"0"),enumMemberType("FirstEnum",numberType(),"1")])'),
  primitive('FirstEnum.Zero', 'enumMemberType("FirstEnum",numberType(),"0")'),
  primitive('SecondEnum.Zero', 'enumMemberType("SecondEnum",numberType(),"0")'),
  primitive('StringEnum.Label', 'enumMemberType("StringEnum",stringType(),"label")'),
  primitive('true|false', 'unionType([literalType(booleanType(),"true"),literalType(booleanType(),"false")])'),
  primitive('any|number', 'unionType([anyType(),numberType()])'),
  primitive('unknown|number', 'unionType([unknownType(),numberType()])'),
  primitive('never|number', 'unionType([neverType(),numberType()])'),
  primitive('any&never', 'intersectionType([anyType(),neverType()])'),
  primitive('unknown&number', 'intersectionType([unknownType(),numberType()])'),
  primitive('null&{}', 'intersectionType([nullType(),structType([])])'),
  primitive('number&object', 'intersectionType([numberType(),objectType()])'),
  primitive('any extends number ? string : boolean', 'conditionalType(anyType(),numberType(),stringType(),booleanType())'),
  primitive('unknown extends number ? string : boolean', 'conditionalType(unknownType(),numberType(),stringType(),booleanType())'),
  primitive('Select<number|string>', 'instantiateType(genericType(["T"],conditionalType(parameterType("T"),numberType(),listType(parameterType("T")),parameterType("T"))),[unionType([numberType(),stringType()])])'),
  primitive('Select<never>', 'instantiateType(genericType(["T"],conditionalType(parameterType("T"),numberType(),listType(parameterType("T")),parameterType("T"))),[neverType()])'),
  primitive('Awaited<Promise<Promise<number>>>', 'awaitedType(promiseType(promiseType(numberType())))'),
  primitive('ConstructorParameters<new(a:number)=>object>', 'constructorParametersType(constructorType([parameterSpec(numberType())],objectType()))'),
  primitive('InstanceType<new(a:number)=>{a:number}>', 'instanceType(constructorType([parameterSpec(numberType())],structType([("a",numberType())])))'),
  primitive('<T>(a:T)=>T', 'genericFunctionType(["T"],functionType([parameterSpec(parameterType("T"))],parameterType("T")))'),
  primitive('<T>(a:T[])=>T', 'genericFunctionType(["T"],functionType([parameterSpec(listType(parameterType("T")))],parameterType("T")))'),
  primitive('<T>(a:T)=>number', 'genericFunctionType(["T"],functionType([parameterSpec(parameterType("T"))],numberType()))'),
  primitive('<T,U>(a:T)=>U', 'genericFunctionType(["T","U"],functionType([parameterSpec(parameterType("T"))],parameterType("U")))'),
]

const selected = process.env.TYPE_MODEL_FILTER
const cases = []
for (const actual of types) {
  for (const expected of types) {
    if (selected && !`${actual.ts} -> ${expected.ts}`.includes(selected)) continue
    cases.push({ id: `c${cases.length}`, actual: actual.ts, expected: expected.ts, actualYL: actual.yl, expectedYL: expected.yl })
  }
}

const declarations = types.map(type => type.yl.match(/\b[A-Za-z]+Type\b/g) || []).flat()
const imports = [...new Set([...declarations, 'isAssignableTo', 'parameterSpec', 'tupleElementSpec', 'fieldType'])].sort()
const typing = readFileSync(resolve('examples/11-compound-types/typescript/definition/typing.yl'), 'utf8')
writeFileSync(resolve(output, 'typing.yl'), typing)
writeFileSync(resolve(output, '00-query-prelude.yl'), readFileSync(resolve('examples/11-compound-types/typescript/definition/00-query-prelude.yl'), 'utf8'))
writeFileSync(resolve(output, 'language.yl'), `import { ${imports.join(', ')} } from "./typing"
import { prepareTypeQueries } from "./00-query-prelude"
import { text } from "core/query"
import { error } from "core/diagnostics"
operation descriptor(value) = match (value) {
${types.map((item, index) => `    "t${index}" => ${item.yl}`).join(',\n')},
    _ => absent
}
operation accepted(identity, actual, expected) = match (identity) {
    "missing" => false,
    _ => isAssignableTo(actual, expected)
}
node Case = identity: /c[0-9]+/ ":" actual: /t[0-9]+/ ">" expected: /t[0-9]+/ ";" {
    semantics {
        when !accepted(text(identity), descriptor(text(actual)), descriptor(text(expected))) { error(text(identity), self) }
    }
}
node Program = Case*
trivia Whitespace = /\\s+/
entry Program { trivia Whitespace }
`)
const inputFor = items => items.map(item => `${item.id}:t${types.findIndex(type => type.ts === item.actual)}>t${types.findIndex(type => type.ts === item.expected)};`).join('\n')
const prelude = 'enum FirstEnum { Zero, One } enum SecondEnum { Zero, One } enum StringEnum { Label = "label" } type Select<T> = T extends number ? T[] : T;\n'
writeFileSync(resolve(output, 'oracle.ts'), prelude + cases.map((item, index) => `declare const source${index}: ${item.actual};\nconst target${index}: ${item.expected} = source${index};`).join('\n'))

function run(command, args) {
  const result = spawnSync(command, args, { encoding: 'utf8', timeout: 120_000, windowsHide: true, maxBuffer: 32 * 1024 * 1024 })
  if (result.error) throw result.error
  if (result.signal) throw new Error(`${command} terminated by ${result.signal}`)
  return result
}
const artifact = resolve(output, 'matrix.ylc')
const compiled = run(executable, ['compile', resolve(output, 'language.yl'), '-o', artifact])
if (compiled.status !== 0) throw new Error(compiled.stderr || compiled.stdout)
const diagnostics = []
for (let start = 0; start < cases.length; start += 64) {
  writeFileSync(resolve(output, 'program.txt'), inputFor(cases.slice(start, start + 64)))
  const yl = run(executable, ['language', artifact, 'check', resolve(output, 'program.txt'), '--json'])
  diagnostics.push(...JSON.parse(yl.stdout))
  if ((start + 64) % 256 === 0 || start + 64 >= cases.length) console.log(`YL checked ${Math.min(start + 64, cases.length)}/${cases.length}`)
}
const invalid = diagnostics.filter(item => item.code !== 'query.diagnostic' || !/^c\d+$/.test(item.message))
if (invalid.length) throw new Error(`Unexpected YL diagnostics: ${JSON.stringify(invalid)}`)
const ylRejected = new Set(diagnostics.map(item => item.message))
const ts = run(process.execPath, [oracle, '--strict', '--noEmit', '--target', 'ES2022', '--module', 'ESNext', '--ignoreConfig', '--pretty', 'false', resolve(output, 'oracle.ts')])
const tsRejected = new Set([...ts.stdout.matchAll(/oracle\.ts\((\d+),\d+\): error/g)].map(match => cases[Math.floor((Number(match[1]) - 2) / 2)].id))
if (ts.status !== 0 && tsRejected.size === 0) throw new Error(ts.stdout + ts.stderr)
const results = cases.map(item => ({ id: item.id, actual: item.actual, expected: item.expected, yl: !ylRejected.has(item.id), typescript: !tsRejected.has(item.id), success: ylRejected.has(item.id) === tsRejected.has(item.id) }))
const failures = results.filter(item => !item.success)
const version = run(process.execPath, [oracle, '--version']).stdout.trim()
const report = { oracle: version, cases: cases.length, passed: cases.length - failures.length, results, failures }
writeFileSync(resolve(output, 'report.json'), JSON.stringify(report, null, 2) + '\n')
for (const item of failures) console.log(`FAIL ${item.actual} -> ${item.expected}: YL=${item.yl} TS=${item.typescript}`)
console.log(`${report.passed}/${report.cases} pure type assignments agree with TypeScript`)
process.exitCode = failures.length ? 1 : 0
