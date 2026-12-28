use std::collections::BTreeMap;
use your_language::semantics::{queries::QueryKey, AnalysisResult, SemanticEngine, SemanticValue};

fn evaluate(actions: &str) -> AnalysisResult {
    let source = format!(
        r#"
import {{ contribute, isPresent, equal }} from "core/query"
import {{ numberType, stringType, tupleType, listType, unionType, structType,
          parameterType, genericType, instantiateType, isIdenticalTo, isAssignableTo, typeOf, unknownType,
          anyType, neverType, literalType, nullType, undefinedType, voidType, objectType, booleanType,
          intersectionType, fieldType, partialType, requiredType, readonlyType, propertyType, propertyReadonly,
          keyofType, indexedAccessType, pickType, omitType, excludeType, extractType, nonNullableType,
          functionType, parameterSpec, returnType, parametersType, conditionalType, widenType,
          mappedType, recordType, promiseType, awaitedType, constructorType, instanceType,
          constructorParametersType, enumMemberType, enumType, freshStructType, markFreshType,
          genericFunctionType, inferTypeArguments, namedType, defineNamedType, resolveNamedType,
          rawTypeOf, annotateWithType }} from "./typing"
symbol first
symbol second
symbol third
node Program = "x" {{ semantics {{ {actions} }} }}
entry Program
"#
    );
    let engine = SemanticEngine::default();
    let language = engine
        .compile(
            "language.yl",
            &BTreeMap::from([
                ("language.yl".into(), source),
                (
                    "typing.yl".into(),
                    include_str!("../examples/11-compound-types/typescript/definition/typing.yl")
                        .into(),
                ),
            ]),
        )
        .unwrap();
    let loaded = engine.load(&language.to_bytes().unwrap()).unwrap();
    let result = engine.analyze(&loaded, "program", "x");
    assert!(result.diagnostics.is_empty(), "{:#?}", result.diagnostics);
    result
}

fn boolean(result: &AnalysisResult, key: &str) -> bool {
    match result
        .graph
        .query_entries
        .iter()
        .find(|entry| entry.key == QueryKey::Text(key.into()))
        .map(|entry| &entry.value)
    {
        Some(SemanticValue::Bool(value)) => *value,
        value => panic!("Expected boolean result for {key}, got {value:?}"),
    }
}

#[test]
fn authored_comparison_policy_handles_structural_identity_invariant_lists_and_unions() {
    let result = evaluate(
        r#"
        small := structType([("name", stringType())])
        large := structType([("name", stringType()), ("age", numberType())])
        reversed := structType([("age", numberType()), ("name", stringType())])
        mixed := unionType([numberType(), stringType()])
        contribute("extraFieldsAssignable", isAssignableTo(large, small))
        contribute("extraFieldsIdentical", isIdenticalTo(large, small))
        contribute("fieldOrder", isIdenticalTo(large, reversed))
        contribute("tupleOrder", isIdenticalTo(tupleType([numberType(), stringType()]), tupleType([stringType(), numberType()])))
        contribute("listInvariant", isAssignableTo(listType(numberType()), listType(mixed)))
        contribute("unionOrder", isIdenticalTo(mixed, unionType([stringType(), numberType()])))
        contribute("unionDedupe", isIdenticalTo(unionType([numberType(), numberType()]), numberType()))
        contribute("unionMember", isAssignableTo(numberType(), mixed))
        contribute("unionAllMembers", isAssignableTo(mixed, numberType()))
    "#,
    );
    for (key, expected) in [
        ("extraFieldsAssignable", true),
        ("extraFieldsIdentical", false),
        ("fieldOrder", true),
        ("tupleOrder", false),
        ("listInvariant", true),
        ("unionOrder", true),
        ("unionDedupe", true),
        ("unionMember", true),
        ("unionAllMembers", false),
    ] {
        assert_eq!(boolean(&result, key), expected, "{key}");
    }
}

#[test]
fn generic_substitution_is_nested_explicit_and_keeps_template_parameters_independent() {
    let result = evaluate(
        r#"
        box := genericType([first], structType([("value", parameterType(first))]))
        envelope := genericType([second], structType([("box", instantiateType(box, [parameterType(second)]))]))
        numberEnvelope := instantiateType(envelope, [numberType()])
        stringEnvelope := instantiateType(envelope, [stringType()])
        contribute("numberInstance", isIdenticalTo(numberEnvelope, structType([("box", structType([("value", numberType())]))])))
        contribute("stringInstance", isIdenticalTo(stringEnvelope, structType([("box", structType([("value", stringType())]))])))
        contribute("differentInstances", isIdenticalTo(numberEnvelope, stringEnvelope))
        contribute("originalTemplate", isIdenticalTo(instantiateType(box, [parameterType(first)]), structType([("value", parameterType(first))])))
        contribute("wrongArity", isPresent(instantiateType(box, [])))
    "#,
    );
    for (key, expected) in [
        ("numberInstance", true),
        ("stringInstance", true),
        ("differentInstances", false),
        ("originalTemplate", true),
        ("wrongArity", false),
    ] {
        assert_eq!(boolean(&result, key), expected, "{key}");
    }
}

#[test]
fn absent_targets_end_queries_but_present_untyped_targets_remain_unknown() {
    let result = evaluate(
        r#"
        contribute("absentType", isPresent(typeOf(absent)))
        contribute("presentUnknown", equal(typeOf(self), unknownType()))
    "#,
    );
    assert!(!boolean(&result, "absentType"));
    assert!(boolean(&result, "presentUnknown"));
}

#[test]
fn strict_top_bottom_literal_and_nullability_policy() {
    let result = evaluate(
        r#"
        contribute("literalToBase", isAssignableTo(literalType(numberType(), "1"), numberType()))
        contribute("baseToLiteral", isAssignableTo(numberType(), literalType(numberType(), "1")))
        contribute("differentLiterals", isAssignableTo(literalType(numberType(), "1"), literalType(numberType(), "2")))
        contribute("literalUnion", isAssignableTo(literalType(stringType(), "a"), unionType([literalType(stringType(), "a"), literalType(stringType(), "b")])))
        contribute("unknownToNumber", isAssignableTo(unknownType(), numberType()))
        contribute("numberToUnknown", isAssignableTo(numberType(), unknownType()))
        contribute("anyToNever", isAssignableTo(anyType(), neverType()))
        contribute("neverToNumber", isAssignableTo(neverType(), numberType()))
        contribute("anyNotIdentical", isIdenticalTo(anyType(), numberType()))
        contribute("nullNotNumber", isAssignableTo(nullType(), numberType()))
        contribute("undefinedToVoid", isAssignableTo(undefinedType(), voidType()))
        contribute("voidNotUndefined", isAssignableTo(voidType(), undefinedType()))
        contribute("emptyUnionNever", isIdenticalTo(unionType([]), neverType()))
        contribute("objectAcceptsStruct", isAssignableTo(structType([]), objectType()))
        contribute("objectRejectsString", isAssignableTo(stringType(), objectType()))
    "#,
    );
    for (key, expected) in [
        ("literalToBase", true),
        ("baseToLiteral", false),
        ("differentLiterals", false),
        ("literalUnion", true),
        ("unknownToNumber", false),
        ("numberToUnknown", true),
        ("anyToNever", false),
        ("neverToNumber", true),
        ("anyNotIdentical", false),
        ("nullNotNumber", false),
        ("undefinedToVoid", true),
        ("voidNotUndefined", false),
        ("emptyUnionNever", true),
        ("objectAcceptsStruct", true),
        ("objectRejectsString", false),
    ] {
        assert_eq!(boolean(&result, key), expected, "{key}");
    }
}

#[test]
fn optional_fields_properties_and_utility_types() {
    let result = evaluate(
        r#"
        base := structType([fieldType("name", stringType()), fieldType("count", numberType(), true)])
        all := requiredType(base)
        contribute("emptyPartial", isAssignableTo(structType([]), partialType(base)))
        contribute("emptyRequired", isAssignableTo(structType([]), all))
        contribute("optionalCannotRequired", isAssignableTo(base, all))
        contribute("readOptional", isIdenticalTo(propertyType(base, "count"), unionType([numberType(), undefinedType()])))
        contribute("readOnly", propertyReadonly(readonlyType(base), "name"))
        contribute("pick", isIdenticalTo(pickType(base, literalType(stringType(), "name")), structType([("name", stringType())])))
        contribute("omit", isIdenticalTo(omitType(base, literalType(stringType(), "count")), structType([("name", stringType())])))
        contribute("keyof", isIdenticalTo(keyofType(base), unionType([literalType(stringType(), "name"), literalType(stringType(), "count")])))
        contribute("indexed", isIdenticalTo(indexedAccessType(base, literalType(stringType(), "name")), stringType()))
        contribute("arrayIndexed", isIdenticalTo(indexedAccessType(listType(numberType()), numberType()), numberType()))
        contribute("tupleIndexed", isIdenticalTo(indexedAccessType(tupleType([stringType(), numberType()]), literalType(numberType(), "1")), numberType()))
        contribute("exclude", isIdenticalTo(excludeType(unionType([numberType(), stringType()]), numberType()), stringType()))
        contribute("extract", isIdenticalTo(extractType(unionType([numberType(), stringType()]), numberType()), numberType()))
        contribute("nonnullable", isIdenticalTo(nonNullableType(unionType([numberType(), nullType(), undefinedType()])), numberType()))
    "#,
    );
    for (key, expected) in [
        ("emptyPartial", true),
        ("emptyRequired", false),
        ("optionalCannotRequired", false),
        ("readOptional", true),
        ("readOnly", true),
        ("pick", true),
        ("omit", true),
        ("keyof", true),
        ("indexed", true),
        ("arrayIndexed", true),
        ("tupleIndexed", true),
        ("exclude", true),
        ("extract", true),
        ("nonnullable", true),
    ] {
        assert_eq!(boolean(&result, key), expected, "{key}");
    }
}

#[test]
fn function_variance_and_void_return_discard() {
    let result = evaluate(
        r#"
        broad := unionType([numberType(), stringType()])
        narrowFn := functionType([parameterSpec(numberType())], numberType())
        broadFn := functionType([parameterSpec(broad)], numberType())
        contribute("contravariance", isAssignableTo(broadFn, narrowFn))
        contribute("rejectNarrowInput", isAssignableTo(narrowFn, broadFn))
        contribute("discardReturn", isAssignableTo(narrowFn, functionType([parameterSpec(numberType())], voidType())))
        contribute("fewerParameters", isAssignableTo(functionType([], numberType()), narrowFn))
        contribute("requiredExtra", isAssignableTo(narrowFn, functionType([], numberType())))
        contribute("return", isIdenticalTo(returnType(narrowFn), numberType()))
        contribute("parameters", isIdenticalTo(parametersType(narrowFn), tupleType([numberType()])))
        contribute("intersectionFields", isAssignableTo(intersectionType([structType([("a", numberType())]), structType([("b", stringType())])]), structType([("a", numberType()), ("b", stringType())])))
        contribute("tupleToArray", isAssignableTo(tupleType([numberType(), numberType()]), listType(numberType())))
    "#,
    );
    for (key, expected) in [
        ("contravariance", true),
        ("rejectNarrowInput", false),
        ("discardReturn", true),
        ("fewerParameters", true),
        ("requiredExtra", false),
        ("return", true),
        ("parameters", true),
        ("intersectionFields", true),
        ("tupleToArray", true),
    ] {
        assert_eq!(boolean(&result, key), expected, "{key}");
    }
}

#[test]
fn generic_utilities_defer_until_their_type_arguments_are_substituted() {
    let result = evaluate(
        r#"
        model := structType([("name", stringType()), ("age", numberType())])
        keys := genericType([first], keyofType(parameterType(first)))
        get := genericType([first, second], indexedAccessType(parameterType(first), parameterType(second)))
        partial := genericType([first], partialType(parameterType(first)))
        choice := genericType([first], conditionalType(parameterType(first), numberType(), stringType(), booleanType()))
        mapped := genericType([first], mappedType(keyofType(parameterType(first)), second, indexedAccessType(parameterType(first), parameterType(second)), true, true))
        contribute("genericKeys", isIdenticalTo(instantiateType(keys, [model]), unionType([literalType(stringType(), "name"), literalType(stringType(), "age")])))
        contribute("genericIndex", isIdenticalTo(instantiateType(get, [model, literalType(stringType(), "name")]), stringType()))
        contribute("genericPartial", isAssignableTo(structType([]), instantiateType(partial, [model])))
        contribute("genericConditionalTrue", isIdenticalTo(instantiateType(choice, [numberType()]), stringType()))
        contribute("genericConditionalFalse", isIdenticalTo(instantiateType(choice, [stringType()]), booleanType()))
        contribute("mapped", isIdenticalTo(instantiateType(mapped, [model]), readonlyType(partialType(model))))
        contribute("recordFinite", isIdenticalTo(recordType(unionType([literalType(stringType(), "a"), literalType(stringType(), "b")]), numberType()), structType([("a", numberType()), ("b", numberType())])))
        contribute("recordIndex", isAssignableTo(structType([("a", numberType())]), recordType(stringType(), numberType())))
        contribute("recordReject", isAssignableTo(structType([("a", stringType())]), recordType(stringType(), numberType())))
        contribute("unionKeys", isIdenticalTo(keyofType(unionType([model, structType([("name", numberType())])])), literalType(stringType(), "name")))
        contribute("unionUnknown", isIdenticalTo(unionType([numberType(), unknownType()]), unknownType()))
        contribute("unionAny", isIdenticalTo(unionType([numberType(), anyType()]), anyType()))
        contribute("unionLiteral", isIdenticalTo(unionType([numberType(), literalType(numberType(), "1")]), numberType()))
    "#,
    );
    for (key, expected) in [
        ("genericKeys", true),
        ("genericIndex", true),
        ("genericPartial", true),
        ("genericConditionalTrue", true),
        ("genericConditionalFalse", true),
        ("mapped", true),
        ("recordFinite", true),
        ("recordIndex", true),
        ("recordReject", false),
        ("unionKeys", true),
        ("unionUnknown", true),
        ("unionAny", true),
        ("unionLiteral", true),
    ] {
        assert_eq!(boolean(&result, key), expected, "{key}");
    }
}

#[test]
fn mutable_and_readonly_arrays_and_rest_functions_preserve_types() {
    let result = evaluate(
        r#"
        mutable := listType(numberType())
        frozen := readonlyType(mutable)
        contribute("readonlyTarget", isAssignableTo(mutable, frozen))
        contribute("readonlySource", isAssignableTo(frozen, mutable))
        contribute("readonlyIdentity", isIdenticalTo(frozen, mutable))
        contribute("readonlyIndex", propertyReadonly(frozen, "0"))
        contribute("tupleNotArrayIdentity", isIdenticalTo(tupleType([numberType()]), mutable))
        contribute("readonlyGeneric", isIdenticalTo(instantiateType(genericType([first], readonlyType(listType(parameterType(first)))), [numberType()]), frozen))
        rest := functionType([parameterSpec(listType(numberType()), false, true)], voidType())
        positional := functionType([parameterSpec(numberType()), parameterSpec(numberType())], voidType())
        contribute("restFunction", isAssignableTo(rest, positional))
        contribute("wrongRestFunction", isAssignableTo(rest, functionType([parameterSpec(stringType())], voidType())))
        contribute("rawParameterDescriptors", isAssignableTo(functionType([numberType()], numberType()), functionType([numberType()], voidType())))
        contribute("optionalUndefined", isAssignableTo(structType([("a", undefinedType())]), structType([fieldType("a", numberType(), true)])))
        contribute("nonnullableEmptyObject", isAssignableTo(numberType(), structType([])))
        contribute("nullNotEmptyObject", isAssignableTo(nullType(), structType([])))
        contribute("primitiveIntersection", isIdenticalTo(intersectionType([numberType(), stringType()]), neverType()))
        contribute("distributedIntersection", isIdenticalTo(intersectionType([unionType([numberType(), stringType()]), numberType()]), numberType()))
        contribute("missingIntersectionProperty", isPresent(propertyType(intersectionType([structType([("a", numberType())]), structType([("b", stringType())])]), "c")))
    "#,
    );
    for (key, expected) in [
        ("readonlyTarget", true),
        ("readonlySource", false),
        ("readonlyIdentity", false),
        ("readonlyIndex", true),
        ("tupleNotArrayIdentity", false),
        ("readonlyGeneric", true),
        ("restFunction", true),
        ("wrongRestFunction", false),
        ("rawParameterDescriptors", true),
        ("optionalUndefined", true),
        ("nonnullableEmptyObject", true),
        ("nullNotEmptyObject", false),
        ("primitiveIntersection", true),
        ("distributedIntersection", true),
        ("missingIntersectionProperty", false),
    ] {
        assert_eq!(boolean(&result, key), expected, "{key}");
    }
}

#[test]
fn naked_parameter_conditionals_distribute_with_per_member_branch_substitution() {
    let result = evaluate(
        r#"
        selector := genericType([first], conditionalType(parameterType(first), numberType(), listType(parameterType(first)), parameterType(first)))
        contribute("distribution", isIdenticalTo(instantiateType(selector, [unionType([numberType(), stringType()])]), unionType([listType(numberType()), stringType()])))
        contribute("neverDistribution", isIdenticalTo(instantiateType(selector, [neverType()]), neverType()))
        contribute("concreteUnionNondistribution", isIdenticalTo(conditionalType(unionType([numberType(), stringType()]), numberType(), numberType(), booleanType()), booleanType()))
    "#,
    );
    assert!(boolean(&result, "distribution"));
    assert!(boolean(&result, "neverDistribution"));
    assert!(boolean(&result, "concreteUnionNondistribution"));
}

#[test]
fn optional_and_rest_tuple_positions_lengths_and_substitution() {
    let result = evaluate(
        r#"
        optional := tupleType([numberType(), parameterSpec(stringType(), true)])
        rest := tupleType([numberType(), parameterSpec(listType(stringType()), false, true)])
        contribute("optionalOmitted", isAssignableTo(tupleType([numberType()]), optional))
        contribute("optionalPresent", isAssignableTo(tupleType([numberType(), stringType()]), optional))
        contribute("requiredMissing", isAssignableTo(tupleType([]), optional))
        contribute("optionalSourceRequired", isAssignableTo(optional, tupleType([numberType(), stringType()])))
        contribute("optionalRead", isIdenticalTo(indexedAccessType(optional, literalType(numberType(), "1")), unionType([stringType(), undefinedType()])))
        contribute("optionalLength", isIdenticalTo(propertyType(optional, "length"), unionType([literalType(numberType(), "1"), literalType(numberType(), "2")])))
        contribute("stringTupleIndex", isIdenticalTo(indexedAccessType(optional, literalType(stringType(), "0")), numberType()))
        contribute("restEmpty", isAssignableTo(tupleType([numberType()]), rest))
        contribute("restValues", isAssignableTo(tupleType([numberType(), stringType(), stringType()]), rest))
        contribute("restWrong", isAssignableTo(tupleType([numberType(), numberType()]), rest))
        contribute("restRead", isIdenticalTo(indexedAccessType(rest, literalType(numberType(), "5")), stringType()))
        contribute("restLength", isIdenticalTo(propertyType(rest, "length"), numberType()))
        contribute("partialTuple", isAssignableTo(tupleType([]), partialType(tupleType([numberType(), stringType()]))))
        contribute("requiredTuple", isIdenticalTo(requiredType(optional), tupleType([numberType(), stringType()])))
        contribute("tupleGeneric", isIdenticalTo(instantiateType(genericType([first], tupleType([parameterSpec(parameterType(first), true)])), [numberType()]), tupleType([parameterSpec(numberType(), true)])))
        contribute("parametersMetadata", isIdenticalTo(parametersType(functionType([parameterSpec(numberType()), parameterSpec(stringType(), true)], voidType())), optional))
        contribute("numberIndexRecord", isIdenticalTo(indexedAccessType(recordType(numberType(), stringType()), literalType(numberType(), "0")), stringType()))
        contribute("readonlyRecord", propertyReadonly(readonlyType(recordType(stringType(), numberType())), "x"))
        contribute("partialRecord", isIdenticalTo(propertyType(partialType(recordType(stringType(), numberType())), "x"), unionType([numberType(), undefinedType()])))
        contribute("broadMapped", isIdenticalTo(propertyType(mappedType(stringType(), first, numberType()), "x"), numberType()))
    "#,
    );
    for (key, expected) in [
        ("optionalOmitted", true),
        ("optionalPresent", true),
        ("requiredMissing", false),
        ("optionalSourceRequired", false),
        ("optionalRead", true),
        ("optionalLength", true),
        ("stringTupleIndex", true),
        ("restEmpty", true),
        ("restValues", true),
        ("restWrong", false),
        ("restRead", true),
        ("restLength", true),
        ("partialTuple", true),
        ("requiredTuple", true),
        ("tupleGeneric", true),
        ("parametersMetadata", true),
        ("numberIndexRecord", true),
        ("readonlyRecord", true),
        ("partialRecord", true),
        ("broadMapped", true),
    ] {
        assert_eq!(boolean(&result, key), expected, "{key}");
    }
}

#[test]
fn promises_constructor_signatures_and_nominal_enum_members() {
    let result = evaluate(
        r#"
        box := structType([("value", numberType())])
        constructor := constructorType([parameterSpec(numberType())], box)
        contribute("instance", isIdenticalTo(instanceType(constructor), box))
        contribute("constructorParameters", isIdenticalTo(constructorParametersType(constructor), tupleType([numberType()])))
        contribute("constructorGeneric", isIdenticalTo(instantiateType(genericType([first], constructorType([parameterSpec(parameterType(first))], parameterType(first))), [numberType()]), constructorType([parameterSpec(numberType())], numberType())))
        contribute("promiseCovariance", isAssignableTo(promiseType(numberType()), promiseType(unionType([numberType(), stringType()]))))
        contribute("awaitNested", isIdenticalTo(awaitedType(promiseType(promiseType(numberType()))), numberType()))
        contribute("awaitUnion", isIdenticalTo(awaitedType(unionType([promiseType(numberType()), nullType()])), unionType([numberType(), nullType()])))
        contribute("awaitGeneric", isIdenticalTo(instantiateType(genericType([first], awaitedType(parameterType(first))), [promiseType(numberType())]), numberType()))
        zero := enumMemberType(first, numberType(), "0")
        one := enumMemberType(first, numberType(), "1")
        label := enumMemberType(second, stringType(), "label")
        contribute("enumMemberToEnum", isAssignableTo(zero, enumType(first, [zero, one])))
        contribute("numericLiteralEnum", isAssignableTo(literalType(numberType(), "0"), zero))
        contribute("wrongNumericLiteralEnum", isAssignableTo(literalType(numberType(), "2"), enumType(first, [zero, one])))
        contribute("numberEnum", isAssignableTo(numberType(), zero))
        contribute("enumNumber", isAssignableTo(zero, numberType()))
        contribute("enumLiteral", isAssignableTo(zero, literalType(numberType(), "0")))
        contribute("enumString", isAssignableTo(label, stringType()))
        contribute("stringCannotEnum", isAssignableTo(literalType(stringType(), "label"), label))
        contribute("differentEnums", isAssignableTo(zero, enumMemberType(second, numberType(), "0")))
    "#,
    );
    for (key, expected) in [
        ("instance", true),
        ("constructorParameters", true),
        ("constructorGeneric", true),
        ("promiseCovariance", true),
        ("awaitNested", true),
        ("awaitUnion", true),
        ("awaitGeneric", true),
        ("enumMemberToEnum", true),
        ("numericLiteralEnum", true),
        ("wrongNumericLiteralEnum", false),
        ("numberEnum", true),
        ("enumNumber", true),
        ("enumLiteral", true),
        ("enumString", true),
        ("stringCannotEnum", false),
        ("differentEnums", false),
    ] {
        assert_eq!(boolean(&result, key), expected, "{key}");
    }
}

#[test]
fn fresh_object_excess_properties_and_weak_targets_follow_structural_policy() {
    let result = evaluate(
        r#"
        target := structType([("a", numberType())])
        extra := freshStructType([("a", numberType()), ("b", stringType())])
        contribute("freshExtra", isAssignableTo(extra, target))
        contribute("variableExtra", isAssignableTo(widenType(extra), target))
        contribute("freshUnknown", isAssignableTo(extra, unknownType()))
        contribute("freshAny", isAssignableTo(extra, anyType()))
        contribute("freshRecord", isAssignableTo(extra, recordType(stringType(), unionType([numberType(), stringType()]))))
        contribute("freshIntersection", isAssignableTo(extra, intersectionType([target, structType([("b", stringType())])])))
        contribute("freshUnionKeys", isAssignableTo(extra, unionType([target, structType([("b", stringType())])])))
        discriminated := unionType([structType([("kind", literalType(stringType(), "a")), fieldType("a", numberType(), true)]), structType([("kind", literalType(stringType(), "b")), fieldType("b", numberType(), true)])])
        contribute("discriminatedExcess", isAssignableTo(freshStructType([("kind", literalType(stringType(), "a")), ("b", numberType())]), discriminated))
        contribute("nestedFresh", isAssignableTo(freshStructType([("child", extra)]), structType([("child", target)])))
        contribute("spreadExtra", isAssignableTo(freshStructType([("a", numberType()), ("b", stringType())], ["a"]), target))
        contribute("explicitExtra", isAssignableTo(freshStructType([("a", numberType()), ("b", stringType())], ["b"]), target))
        contribute("weakNoOverlap", isAssignableTo(structType([("b", stringType())]), structType([fieldType("a", numberType(), true)])))
        contribute("weakOverlap", isAssignableTo(structType([("a", numberType()), ("b", stringType())]), structType([fieldType("a", numberType(), true)])))
    "#,
    );
    for (key, expected) in [
        ("freshExtra", false),
        ("variableExtra", true),
        ("freshUnknown", true),
        ("freshAny", true),
        ("freshRecord", true),
        ("freshIntersection", true),
        ("freshUnionKeys", true),
        ("discriminatedExcess", false),
        ("nestedFresh", false),
        ("spreadExtra", true),
        ("explicitExtra", false),
        ("weakNoOverlap", false),
        ("weakOverlap", true),
    ] {
        assert_eq!(boolean(&result, key), expected, "{key}");
    }
}

#[test]
fn generic_callables_and_private_or_protected_field_origins() {
    let result = evaluate(
        r#"
        identity := genericFunctionType([first], functionType([parameterSpec(parameterType(first))], parameterType(first)))
        alpha := genericFunctionType([second], functionType([parameterSpec(parameterType(second))], parameterType(second)))
        numeric := functionType([parameterSpec(numberType())], numberType())
        contribute("genericToSpecific", isAssignableTo(identity, numeric))
        contribute("specificToGeneric", isAssignableTo(numeric, identity))
        contribute("genericAlpha", isAssignableTo(identity, alpha))
        contribute("genericReturnUnknown", isIdenticalTo(returnType(identity), unknownType()))
        contribute("genericDifferentArity", isAssignableTo(genericFunctionType([first, second], functionType([parameterSpec(parameterType(first))], parameterType(second))), identity))
        privateA := structType([fieldType("x",numberType(),false,false,stringType(),false,"private",first)])
        privateB := structType([fieldType("x",numberType(),false,false,stringType(),false,"private",second)])
        protectedA := structType([fieldType("x",numberType(),false,false,stringType(),false,"protected",first)])
        publicOverride := structType([fieldType("x",numberType(),false,false,stringType(),false,"public",first)])
        public := structType([("x",numberType())])
        contribute("privateNominal", isAssignableTo(privateA,privateB))
        contribute("privateNotPublic", isAssignableTo(privateA,public))
        contribute("publicNotPrivate", isAssignableTo(public,privateA))
        contribute("protectedOverride", isAssignableTo(publicOverride,protectedA))
        contribute("privateSubstitutionPreserved", isAssignableTo(instantiateType(genericType([second],privateA),[stringType()]),privateB))
        contribute("privateReadonlyPreserved", isAssignableTo(readonlyType(privateA),privateB))
        contribute("privateWidenPreserved", isAssignableTo(widenType(privateA),privateB))
        contribute("keyofPrivate", isIdenticalTo(keyofType(privateA),neverType()))
        contribute("keyofProtected", isIdenticalTo(keyofType(protectedA),neverType()))
        contribute("keyofPublicOverride", isIdenticalTo(keyofType(publicOverride),literalType(stringType(),"x")))
    "#,
    );
    for (key, expected) in [
        ("genericToSpecific", true),
        ("specificToGeneric", false),
        ("genericAlpha", true),
        ("genericReturnUnknown", true),
        ("genericDifferentArity", true),
        ("privateNominal", false),
        ("privateNotPublic", false),
        ("publicNotPrivate", false),
        ("protectedOverride", true),
        ("privateSubstitutionPreserved", false),
        ("privateReadonlyPreserved", false),
        ("privateWidenPreserved", false),
        ("keyofPrivate", true),
        ("keyofProtected", true),
        ("keyofPublicOverride", true),
    ] {
        assert_eq!(boolean(&result, key), expected, "{key}");
    }
}

#[test]
fn integrated_named_generic_descriptors_unfold_lazily_and_compare_with_visited_pairs() {
    let result = evaluate(
        r#"
        defineNamedType(first,[third],structType([fieldType("value",parameterType(third)),fieldType("next",namedType(first,[parameterType(third)]),true),fieldType("children",listType(namedType(first,[parameterType(third)])),true)]))
        defineNamedType(second,[third],structType([fieldType("value",parameterType(third)),fieldType("next",namedType(second,[parameterType(third)]),true),fieldType("children",listType(namedType(second,[parameterType(third)])),true)]))
        defineNamedType(third,[],namedType(third))
        a := namedType(first,[numberType()])
        b := namedType(second,[numberType()])
        annotateWithType(self,a)
        contribute("recursiveAssignable",isAssignableTo(a,b))
        contribute("recursiveIdentical",isIdenticalTo(a,b))
        contribute("recursiveDifferentArgument",isAssignableTo(a,namedType(second,[stringType()])))
        contribute("finiteLeaf",isAssignableTo(structType([("value",numberType())]),a))
        contribute("wrongLeaf",isAssignableTo(structType([("value",stringType())]),a))
        contribute("property",isIdenticalTo(propertyType(a,"value"),numberType()))
        contribute("index",isIdenticalTo(indexedAccessType(a,literalType(stringType(),"value")),numberType()))
        contribute("optionalProperty",isIdenticalTo(propertyType(a,"next"),unionType([a,undefinedType()])))
        contribute("keyof",isIdenticalTo(keyofType(a),unionType([literalType(stringType(),"value"),literalType(stringType(),"next"),literalType(stringType(),"children")])))
        contribute("partial",isAssignableTo(structType([]),partialType(a)))
        contribute("readonly",propertyReadonly(readonlyType(a),"value"))
        contribute("rawAnnotation",equal(rawTypeOf(self),a))
        contribute("resolvedAnnotation",isIdenticalTo(typeOf(self),resolveNamedType(a)))
        contribute("substitution",isAssignableTo(instantiateType(genericType([third],namedType(first,[parameterType(third)])),[numberType()]),a))
        contribute("cyclicAliasResolves",isPresent(resolveNamedType(namedType(third))))
    "#,
    );
    for (key, expected) in [
        ("recursiveAssignable", true),
        ("recursiveIdentical", true),
        ("recursiveDifferentArgument", false),
        ("finiteLeaf", true),
        ("wrongLeaf", false),
        ("property", true),
        ("index", true),
        ("optionalProperty", true),
        ("keyof", true),
        ("partial", true),
        ("readonly", true),
        ("rawAnnotation", true),
        ("resolvedAnnotation", true),
        ("substitution", true),
        ("cyclicAliasResolves", false),
    ] {
        assert_eq!(boolean(&result, key), expected, "{key}");
    }
}

#[test]
fn named_generic_aliases_materialize_deferred_utility_results() {
    let result = evaluate(
        r#"
        defineNamedType(first,[third],partialType(parameterType(third)))
        defineNamedType(second,[third],keyofType(parameterType(third)))
        defineNamedType("selector",[third],conditionalType(parameterType(third),numberType(),listType(parameterType(third)),parameterType(third)))
        defineNamedType("nested",[third],partialType(pickType(parameterType(third),literalType(stringType(),"name"))))
        model := structType([("name",stringType())])
        annotateWithType(self,namedType(first,[model]))
        contribute("namedPartial",isAssignableTo(structType([]),typeOf(self)))
        contribute("namedPartialProperty",isIdenticalTo(propertyType(namedType(first,[model]),"name"),unionType([stringType(),undefinedType()])))
        contribute("namedKeyof",isIdenticalTo(resolveNamedType(namedType(second,[model])),literalType(stringType(),"name")))
        contribute("namedConditional",isIdenticalTo(namedType("selector",[unionType([numberType(),stringType()])]),unionType([listType(numberType()),stringType()])))
        contribute("namedNested",isAssignableTo(structType([]),namedType("nested",[model])))
        contribute("namedRecordRequired",isAssignableTo(structType([]),recordType(namedType(second,[model]),numberType())))
        contribute("namedMapped",isAssignableTo(structType([("name",numberType())]),mappedType(namedType(second,[model]),third,numberType())))
        contribute("unresolvedDeferred",isAssignableTo(partialType(parameterType(third)),numberType()))
    "#,
    );
    assert!(boolean(&result, "namedPartial"));
    assert!(boolean(&result, "namedPartialProperty"));
    assert!(boolean(&result, "namedKeyof"));
    assert!(boolean(&result, "namedConditional"));
    assert!(boolean(&result, "namedNested"));
    assert!(!boolean(&result, "namedRecordRequired"));
    assert!(boolean(&result, "namedMapped"));
    assert!(!boolean(&result, "unresolvedDeferred"));
}
