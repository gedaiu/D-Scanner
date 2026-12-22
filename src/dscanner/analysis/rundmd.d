module dscanner.analysis.rundmd;

import std.algorithm : any, canFind, filter, map;
import std.conv : to;

import dmd.astcodegen;
import dmd.dmodule : Module;
import dmd.frontend;

import dscanner.analysis.config : Check, StaticAnalysisConfig;
import dscanner.analysis.base : BaseAnalyzerDmd, MessageSet;

import dscanner.analysis.alias_syntax_check : AliasSyntaxCheck;
import dscanner.analysis.always_curly : AlwaysCurlyCheck;
import dscanner.analysis.asm_style : AsmStyleCheck;
import dscanner.analysis.assert_without_msg : AssertWithoutMessageCheck;
import dscanner.analysis.auto_function : AutoFunctionChecker;
import dscanner.analysis.auto_ref_assignment : AutoRefAssignmentCheck;
import dscanner.analysis.body_on_disabled_funcs : BodyOnDisabledFuncsCheck;
import dscanner.analysis.builtin_property_names : BuiltinPropertyNameCheck;
import dscanner.analysis.constructors : ConstructorCheck;
import dscanner.analysis.cyclomatic_complexity : CyclomaticComplexityCheck;
import dscanner.analysis.del : DeleteCheck;
import dscanner.analysis.enumarrayliteral : EnumArrayVisitor;
import dscanner.analysis.explicitly_annotated_unittests : ExplicitlyAnnotatedUnittestCheck;
import dscanner.analysis.final_attribute : FinalAttributeChecker;
import dscanner.analysis.function_attributes : FunctionAttributeCheck;
import dscanner.analysis.has_public_example : HasPublicExampleCheck;
import dscanner.analysis.if_constraints_indent : IfConstraintsIndentCheck;
import dscanner.analysis.ifelsesame : IfElseSameCheck;
import dscanner.analysis.early_return : EarlyReturnCheck;
import dscanner.analysis.nested_if : NestedIfCheck;
import dscanner.analysis.else_if_chain : ElseIfChainCheck;
import dscanner.analysis.statement_spacing : StatementSpacingCheck;
import dscanner.analysis.attribute_line : AttributeLineCheck;
import dscanner.analysis.call_wrap : CallWrapCheck;
import dscanner.analysis.append_in_loop : AppendInLoopCheck;
import dscanner.analysis.array_iteration : ArrayIterationCheck;
import dscanner.analysis.non_final_class : NonFinalClassCheck;
import dscanner.analysis.missing_nogc : MissingNogcCheck;
import dscanner.analysis.raw_loop : RawLoopCheck;
import dscanner.analysis.nested_loop : NestedLoopCheck;
import dscanner.analysis.imports_sortedness : ImportSortednessCheck;
import dscanner.analysis.incorrect_infinite_range : IncorrectInfiniteRangeCheck;
import dscanner.analysis.label_var_same_name_check : LabelVarNameCheck;
import dscanner.analysis.lambda_return_check : LambdaReturnCheck;
import dscanner.analysis.length_subtraction : LengthSubtractionCheck;
import dscanner.analysis.line_length : LineLengthCheck;
import dscanner.analysis.local_imports : LocalImportCheck;
import dscanner.analysis.logic_precedence : LogicPrecedenceCheck;
import dscanner.analysis.max_boolean_operators : MaxBooleanOperatorsCheck;
import dscanner.analysis.http_timeout : HttpTimeoutCheck;
import dscanner.analysis.forwarding_class : ForwardingClassCheck;
import dscanner.analysis.test_imports_subject : TestImportsSubjectCheck;
import dscanner.analysis.public_import_only_module : PublicImportOnlyModuleCheck;
import dscanner.analysis.module_name_matches_file : ModuleNameMatchesFileCheck;
import dscanner.analysis.max_asserts : MaxAssertsCheck;
import dscanner.analysis.test_conditionals : TestConditionalsCheck;
import dscanner.analysis.test_loops : TestLoopsCheck;
import dscanner.analysis.test_name_should : TestNameShouldCheck;
import dscanner.analysis.declaration_spacing : DeclarationSpacingCheck;
import dscanner.analysis.nondeterministic_tests : NondeterministicTestsCheck;
import dscanner.analysis.forbidden_imports : ForbiddenImportsCheck;
import dscanner.analysis.cross_layer_import : CrossLayerImportCheck;
import dscanner.analysis.parameter_clump : ParameterClumpCheck;
import dscanner.analysis.feature_envy : FeatureEnvyCheck;
import dscanner.analysis.unused_imports : UnusedImportsCheck;
import dscanner.analysis.unittest_string_name : UnittestStringNameCheck;
import dscanner.analysis.hybrid_class : HybridClassCheck;
import dscanner.analysis.hidden_concept : HiddenConceptCheck;
import dscanner.analysis.commented_code : CommentedCodeCheck;
import dscanner.analysis.closing_brace_comment : ClosingBraceCommentCheck;
import dscanner.analysis.max_comment_lines : CommentLineLimits, MaxCommentLinesCheck;
import dscanner.analysis.declare_near_use : DeclareNearUseCheck;
import dscanner.analysis.param_mutation : ParamMutationCheck;
import dscanner.analysis.callee_below_caller : CalleeBelowCallerCheck;
import dscanner.analysis.flag_params : FlagParamsCheck;
import dscanner.analysis.explicit_return_type : ExplicitReturnTypeCheck;
import dscanner.analysis.negative_names : NegativeNamesCheck;
import dscanner.analysis.member_chain : MemberChainCheck;
import dscanner.analysis.vague_names : VagueNamesCheck;
import dscanner.analysis.polymorphism : PolymorphismCheck;
import dscanner.analysis.catch_control_flow : CatchControlFlowCheck;
import dscanner.analysis.enforce : EnforceCheck;
import dscanner.analysis.mismatched_args : MismatchedArgumentCheck;
import dscanner.analysis.numbers : NumberStyleCheck;
import dscanner.analysis.objectconst : ObjectConstCheck;
import dscanner.analysis.opequals_without_tohash : OpEqualsWithoutToHashCheck;
import dscanner.analysis.pokemon : PokemonExceptionCheck;
import dscanner.analysis.properly_documented_public_functions : ProperlyDocumentedPublicFunctions;
import dscanner.analysis.range : BackwardsRangeCheck;
import dscanner.analysis.redundant_attributes : RedundantAttributesCheck;
import dscanner.analysis.redundant_parens : RedundantParenCheck;
import dscanner.analysis.redundant_storage_class : RedundantStorageClassCheck;
import dscanner.analysis.static_if_else : StaticIfElse;
import dscanner.analysis.style : StyleChecker;
import dscanner.analysis.trust_too_much : TrustTooMuchCheck;
import dscanner.analysis.undocumented : UndocumentedDeclarationCheck;
import dscanner.analysis.unmodified : UnmodifiedFinder;
import dscanner.analysis.unused_label : UnusedLabelCheck;
import dscanner.analysis.unused_parameter : UnusedParameterCheck;
import dscanner.analysis.unused_result : UnusedResultChecker;
import dscanner.analysis.unused_variable : UnusedVariableCheck;
import dscanner.analysis.useless_assert : UselessAssertCheck;
import dscanner.analysis.useless_initializer : UselessInitializerChecker;
import dscanner.analysis.vcall_in_ctor : VcallCtorChecker;
import dscanner.analysis.allman : AllManCheck;
import dscanner.analysis.duplicate_code : CloneCollector, DuplicateCodeCheck;

version (unittest)
	enum ut = true;
else
	enum ut = false;

Module parseDmdModule(string fileName, string sourceCode)
{
	setupDmd();

	auto code = sourceCode;

	if (code[$ - 1] != '\0')
	{
		code ~= '\0';
	}

	auto dmdModule = dmd.frontend.parseModule(cast(const(char)[]) fileName, cast(const (char)[]) code);
	return dmdModule.module_;
}

private void setupDmd()
{
	import std.path : dirName;
	import dmd.globals : global, ImportPathInfo;

	auto dmdParentDir = dirName(dirName(dirName(dirName(__FILE_FULL_PATH__))));
	auto dmdDirPath = dmdParentDir ~ "/dmd" ~ "\0";
	auto druntimeDirPath = dmdParentDir ~ "/dmd/druntime/src" ~ "\0";
	global.params.useUnitTests = true;
	global.path.push(ImportPathInfo(dmdDirPath.ptr));
	global.path.push(ImportPathInfo(druntimeDirPath.ptr));
	global.errors = 0;
	initDMD();
	setupIdentifierTables();
}

/// The checks that lex a file again share `global.compileEnv`, whose identifier tables only the
/// dmd driver fills in; without them the first non ASCII identifier calls a null lookup
private void setupIdentifierTables()
{
	import dmd.common.charactertables : IdentifierCharLookup, IdentifierTable;
	import dmd.globals : global;

	global.compileEnv.cCharLookupTable = IdentifierCharLookup.forTable(IdentifierTable.LR);
	global.compileEnv.dCharLookupTable = IdentifierCharLookup.forTable(IdentifierTable.LR);
}

/// a check that lexes the file again reads non ASCII identifiers once a module is parsed
unittest
{
	import dmd.globals : global;
	import dscanner.analysis.config : Check, disabledConfig, StaticAnalysisConfig;
	import std.file : remove, write;

	global.compileEnv.cCharLookupTable = typeof(global.compileEnv.cCharLookupTable).init;
	global.compileEnv.dCharLookupTable = typeof(global.compileEnv.dCharLookupTable).init;

	enum fileName = "unicode_identifier_test.d";
	enum code = "int \u00e9t\u00e9 = 1;\nint été = 2;\n";
	write(fileName, code);
	scope (exit)
		remove(fileName);

	StaticAnalysisConfig config = disabledConfig();
	config.long_line_check = Check.enabled;

	auto parsed = parseDmdModule(fileName, code);
	assert(analyzeDmd(fileName, parsed, "unicode_identifier_test", config)[].empty);
}

MessageSet analyzeDmd(string fileName, ASTCodegen.Module m, const char[] moduleName, const StaticAnalysisConfig config,
	CloneCollector cloneCollector = null)
{
	MessageSet set = new MessageSet;
	auto visitors = getDmdAnalyzersForModuleAndConfig(fileName, config, moduleName, cloneCollector);

	foreach (visitor; visitors)
	{
		m.accept(visitor);

		foreach (message; visitor.messages)
		{
			set.insert(message);
		}
	}

	return set;
}

BaseAnalyzerDmd[] getDmdAnalyzersForModuleAndConfig(string fileName, const StaticAnalysisConfig config,
	const char[] moduleName, CloneCollector cloneCollector = null)
{
	BaseAnalyzerDmd[] visitors;

	if (moduleName.shouldRunDmd!(ObjectConstCheck!ASTCodegen)(config))
	{
		visitors ~= new ObjectConstCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(EnumArrayVisitor!ASTCodegen)(config))
	{
		visitors ~= new EnumArrayVisitor!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(DeleteCheck!ASTCodegen)(config))
	{
		visitors ~= new DeleteCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(FinalAttributeChecker!ASTCodegen)(config))
	{
		visitors ~= new FinalAttributeChecker!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(ImportSortednessCheck!ASTCodegen)(config))
	{
		visitors ~= new ImportSortednessCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(IncorrectInfiniteRangeCheck!ASTCodegen)(config))
	{
		visitors ~= new IncorrectInfiniteRangeCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(RedundantAttributesCheck!ASTCodegen)(config))
	{
		visitors ~= new RedundantAttributesCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(LengthSubtractionCheck!ASTCodegen)(config))
	{
		visitors ~= new LengthSubtractionCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(AliasSyntaxCheck!ASTCodegen)(config))
	{
		visitors ~= new AliasSyntaxCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(ExplicitlyAnnotatedUnittestCheck!ASTCodegen)(config))
	{
		visitors ~= new ExplicitlyAnnotatedUnittestCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(ConstructorCheck!ASTCodegen)(config))
	{
		visitors ~= new ConstructorCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(AssertWithoutMessageCheck!ASTCodegen)(config))
	{
		visitors ~= new AssertWithoutMessageCheck!ASTCodegen(
			fileName,
			config.assert_without_msg == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(LocalImportCheck!ASTCodegen)(config))
	{
		visitors ~= new LocalImportCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(OpEqualsWithoutToHashCheck!ASTCodegen)(config))
	{
		visitors ~= new OpEqualsWithoutToHashCheck!ASTCodegen(
			fileName,
			config.opequals_tohash_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(TrustTooMuchCheck!ASTCodegen)(config))
	{
		visitors ~= new TrustTooMuchCheck!ASTCodegen(
			fileName,
			config.trust_too_much == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(AutoRefAssignmentCheck!ASTCodegen)(config))
	{
		visitors ~= new AutoRefAssignmentCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(LogicPrecedenceCheck!ASTCodegen)(config))
	{
		visitors ~= new LogicPrecedenceCheck!ASTCodegen(
			fileName,
			config.logical_precedence_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(UnusedLabelCheck!ASTCodegen)(config))
	{
		visitors ~= new UnusedLabelCheck!ASTCodegen(
			fileName,
			config.unused_label_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(BuiltinPropertyNameCheck!ASTCodegen)(config))
	{
		visitors ~= new BuiltinPropertyNameCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(PokemonExceptionCheck!ASTCodegen)(config))
	{
		visitors ~= new PokemonExceptionCheck!ASTCodegen(
			fileName,
			config.exception_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(BackwardsRangeCheck!ASTCodegen)(config))
	{
		visitors ~= new BackwardsRangeCheck!ASTCodegen(
			fileName,
			config.backwards_range_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(ProperlyDocumentedPublicFunctions!ASTCodegen)(config))
	{
		visitors ~= new ProperlyDocumentedPublicFunctions!ASTCodegen(
			fileName,
			config.properly_documented_public_functions == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(RedundantParenCheck!ASTCodegen)(config))
	{
		visitors ~= new RedundantParenCheck!ASTCodegen(
			fileName,
			config.redundant_parens_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(StaticIfElse!ASTCodegen)(config))
	{
		visitors ~= new StaticIfElse!ASTCodegen(
			fileName,
			config.static_if_else_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(UselessAssertCheck!ASTCodegen)(config))
	{
		visitors ~= new UselessAssertCheck!ASTCodegen(
			fileName,
			config.useless_assert_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(AsmStyleCheck!ASTCodegen)(config))
	{
		visitors ~= new AsmStyleCheck!ASTCodegen(
			fileName,
			config.asm_style_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(RedundantStorageClassCheck!ASTCodegen)(config))
	{
		visitors ~= new RedundantStorageClassCheck!ASTCodegen(
			fileName,
			config.redundant_storage_classes == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(NumberStyleCheck!ASTCodegen)(config))
	{
		visitors ~= new NumberStyleCheck!ASTCodegen(
			fileName,
			config.number_style_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(IfElseSameCheck!ASTCodegen)(config))
	{
		visitors ~= new IfElseSameCheck!ASTCodegen(
			fileName,
			config.if_else_same_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(NestedIfCheck!ASTCodegen)(config))
	{
		visitors ~= new NestedIfCheck!ASTCodegen(
			fileName,
			config.nested_if_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(ElseIfChainCheck!ASTCodegen)(config))
	{
		visitors ~= new ElseIfChainCheck!ASTCodegen(
			fileName,
			config.else_if_chain_check == Check.skipTests && !ut,
			config.max_else_if
		);
	}

	if (moduleName.shouldRunDmd!(StatementSpacingCheck!ASTCodegen)(config))
	{
		visitors ~= new StatementSpacingCheck!ASTCodegen(
			fileName,
			config.statement_spacing_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(AttributeLineCheck!ASTCodegen)(config))
	{
		visitors ~= new AttributeLineCheck!ASTCodegen(
			fileName,
			config.attribute_line_check == Check.skipTests && !ut,
			config.max_line_length
		);
	}

	if (moduleName.shouldRunDmd!(CallWrapCheck!ASTCodegen)(config))
	{
		visitors ~= new CallWrapCheck!ASTCodegen(
			fileName,
			config.call_wrap_check == Check.skipTests && !ut,
			config.max_line_length
		);
	}

	if (moduleName.shouldRunDmd!(AppendInLoopCheck!ASTCodegen)(config))
	{
		visitors ~= new AppendInLoopCheck!ASTCodegen(
			fileName,
			config.append_in_loop_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(ArrayIterationCheck!ASTCodegen)(config))
	{
		visitors ~= new ArrayIterationCheck!ASTCodegen(
			fileName,
			config.array_iteration_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(NonFinalClassCheck!ASTCodegen)(config))
	{
		visitors ~= new NonFinalClassCheck!ASTCodegen(
			fileName,
			config.non_final_class_check == Check.skipTests && !ut,
			config.non_final_class_extensible
		);
	}

	if (moduleName.shouldRunDmd!(MissingNogcCheck!ASTCodegen)(config))
	{
		visitors ~= new MissingNogcCheck!ASTCodegen(
			fileName,
			config.missing_nogc_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(RawLoopCheck!ASTCodegen)(config))
	{
		visitors ~= new RawLoopCheck!ASTCodegen(
			fileName,
			config.raw_loop_check == Check.skipTests && !ut,
			config.raw_loop_functions
		);
	}

	if (moduleName.shouldRunDmd!(NestedLoopCheck!ASTCodegen)(config))
	{
		visitors ~= new NestedLoopCheck!ASTCodegen(
			fileName,
			config.nested_loop_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(EarlyReturnCheck!ASTCodegen)(config))
	{
		visitors ~= new EarlyReturnCheck!ASTCodegen(
			fileName,
			config.early_return_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(MaxBooleanOperatorsCheck!ASTCodegen)(config))
	{
		visitors ~= new MaxBooleanOperatorsCheck!ASTCodegen(
			fileName,
			config.max_boolean_operators_check == Check.skipTests && !ut,
			config.max_boolean_operators
		);
	}

	if (moduleName.shouldRunDmd!(EnforceCheck!ASTCodegen)(config))
	{
		visitors ~= new EnforceCheck!ASTCodegen(
			fileName,
			config.enforce_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(CatchControlFlowCheck!ASTCodegen)(config))
	{
		visitors ~= new CatchControlFlowCheck!ASTCodegen(
			fileName,
			config.catch_control_flow_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(PolymorphismCheck!ASTCodegen)(config))
	{
		visitors ~= new PolymorphismCheck!ASTCodegen(
			fileName,
			config.polymorphism_check == Check.skipTests && !ut,
			config.min_polymorphism_branches,
			config.polymorphism_ignored_enums
		);
	}

	if (moduleName.shouldRunDmd!(MemberChainCheck!ASTCodegen)(config))
	{
		visitors ~= new MemberChainCheck!ASTCodegen(
			fileName,
			config.member_chain_check == Check.skipTests && !ut,
			config.max_member_chain,
			config.member_chain_value_steps
		);
	}

	if (moduleName.shouldRunDmd!(VagueNamesCheck!ASTCodegen)(config))
	{
		visitors ~= new VagueNamesCheck!ASTCodegen(
			fileName,
			config.vague_names_check == Check.skipTests && !ut,
			config.vague_names,
			config.vague_type_suffixes
		);
	}

	if (moduleName.shouldRunDmd!(NegativeNamesCheck!ASTCodegen)(config))
	{
		visitors ~= new NegativeNamesCheck!ASTCodegen(
			fileName,
			config.negative_names_check == Check.skipTests && !ut,
			config.negative_names_allowed
		);
	}

	if (moduleName.shouldRunDmd!(ExplicitReturnTypeCheck!ASTCodegen)(config))
	{
		visitors ~= new ExplicitReturnTypeCheck!ASTCodegen(
			fileName,
			config.explicit_return_type_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(FlagParamsCheck!ASTCodegen)(config))
	{
		visitors ~= new FlagParamsCheck!ASTCodegen(
			fileName,
			config.flag_params_check == Check.skipTests && !ut,
			config.flag_params_ignored_calls
		);
	}

	if (moduleName.shouldRunDmd!(ParamMutationCheck!ASTCodegen)(config))
	{
		visitors ~= new ParamMutationCheck!ASTCodegen(
			fileName,
			config.param_mutation_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(CalleeBelowCallerCheck!ASTCodegen)(config))
	{
		visitors ~= new CalleeBelowCallerCheck!ASTCodegen(
			fileName,
			config.callee_below_caller_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(DeclareNearUseCheck!ASTCodegen)(config))
	{
		visitors ~= new DeclareNearUseCheck!ASTCodegen(
			fileName,
			config.declare_near_use_check == Check.skipTests && !ut,
			config.max_declaration_distance
		);
	}

	if (moduleName.shouldRunDmd!(MaxCommentLinesCheck!ASTCodegen)(config))
	{
		visitors ~= new MaxCommentLinesCheck!ASTCodegen(
			fileName,
			config.max_comment_lines_check == Check.skipTests,
			CommentLineLimits([
				config.max_line_comment_lines,
				config.max_block_comment_lines,
				config.max_nesting_comment_lines,
				config.max_doc_line_comment_lines,
				config.max_doc_block_comment_lines,
				config.max_doc_nesting_comment_lines,
			])
		);
	}

	if (moduleName.shouldRunDmd!(CommentedCodeCheck!ASTCodegen)(config))
	{
		visitors ~= new CommentedCodeCheck!ASTCodegen(
			fileName,
			config.commented_code_check == Check.skipTests
		);
	}

	if (moduleName.shouldRunDmd!(ClosingBraceCommentCheck!ASTCodegen)(config))
	{
		visitors ~= new ClosingBraceCommentCheck!ASTCodegen(
			fileName,
			config.closing_brace_comment_check == Check.skipTests
		);
	}

	if (moduleName.shouldRunDmd!(HybridClassCheck!ASTCodegen)(config))
	{
		visitors ~= new HybridClassCheck!ASTCodegen(
			fileName,
			config.hybrid_class_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(HiddenConceptCheck!ASTCodegen)(config))
	{
		visitors ~= new HiddenConceptCheck!ASTCodegen(
			fileName,
			config.hidden_concept_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(ForbiddenImportsCheck!ASTCodegen)(config))
	{
		visitors ~= new ForbiddenImportsCheck!ASTCodegen(
			fileName,
			config.forbidden_imports_check == Check.skipTests && !ut,
			config.forbidden_imports
		);
	}

	if (moduleName.shouldRunDmd!(CrossLayerImportCheck!ASTCodegen)(config))
	{
		visitors ~= new CrossLayerImportCheck!ASTCodegen(
			fileName,
			config.cross_layer_import_check == Check.skipTests && !ut,
			config.layers_file
		);
	}

	if (moduleName.shouldRunDmd!(ParameterClumpCheck!ASTCodegen)(config))
	{
		visitors ~= new ParameterClumpCheck!ASTCodegen(
			fileName,
			config.parameter_clump_check == Check.skipTests && !ut,
			config.parameter_clump_min_size,
			config.parameter_clump_min_same_primitive
		);
	}

	if (moduleName.shouldRunDmd!(FeatureEnvyCheck!ASTCodegen)(config))
	{
		visitors ~= new FeatureEnvyCheck!ASTCodegen(
			fileName,
			config.feature_envy_check == Check.skipTests && !ut,
			config.feature_envy_min_accesses,
			config.feature_envy_ratio,
			config.feature_envy_ignored_types
		);
	}

	if (moduleName.shouldRunDmd!(UnusedImportsCheck!ASTCodegen)(config))
	{
		visitors ~= new UnusedImportsCheck!ASTCodegen(
			fileName,
			config.unused_imports_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(DuplicateCodeCheck!ASTCodegen)(config))
	{
		visitors ~= new DuplicateCodeCheck!ASTCodegen(
			fileName,
			config.duplicate_code_check == Check.skipTests && !ut,
			config.min_clone_nodes,
			config.clone_ignore_literals,
			cloneCollector
		);
	}

	if (moduleName.shouldRunDmd!(UnittestStringNameCheck!ASTCodegen)(config))
	{
		visitors ~= new UnittestStringNameCheck!ASTCodegen(
			fileName,
			config.unittest_string_name_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(MaxAssertsCheck!ASTCodegen)(config))
	{
		visitors ~= new MaxAssertsCheck!ASTCodegen(fileName, config.max_asserts);
	}

	if (moduleName.shouldRunDmd!(TestConditionalsCheck!ASTCodegen)(config))
	{
		visitors ~= new TestConditionalsCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(TestLoopsCheck!ASTCodegen)(config))
	{
		visitors ~= new TestLoopsCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(TestNameShouldCheck!ASTCodegen)(config))
	{
		visitors ~= new TestNameShouldCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(DeclarationSpacingCheck!ASTCodegen)(config))
	{
		visitors ~= new DeclarationSpacingCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(NondeterministicTestsCheck!ASTCodegen)(config))
	{
		visitors ~= new NondeterministicTestsCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(ModuleNameMatchesFileCheck!ASTCodegen)(config))
	{
		visitors ~= new ModuleNameMatchesFileCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(PublicImportOnlyModuleCheck!ASTCodegen)(config))
	{
		visitors ~= new PublicImportOnlyModuleCheck!ASTCodegen(
			fileName,
			config.public_import_only_module_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(TestImportsSubjectCheck!ASTCodegen)(config))
	{
		visitors ~= new TestImportsSubjectCheck!ASTCodegen(fileName);
	}

	if (moduleName.shouldRunDmd!(ForwardingClassCheck!ASTCodegen)(config))
	{
		visitors ~= new ForwardingClassCheck!ASTCodegen(
			fileName,
			config.forwarding_class_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(HttpTimeoutCheck!ASTCodegen)(config))
	{
		visitors ~= new HttpTimeoutCheck!ASTCodegen(
			fileName,
			config.http_timeout_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(CyclomaticComplexityCheck!ASTCodegen)(config))
	{
		visitors ~= new CyclomaticComplexityCheck!ASTCodegen(
			fileName,
			config.cyclomatic_complexity == Check.skipTests && !ut,
			config.max_cyclomatic_complexity.to!int
		);
	}

	if (moduleName.shouldRunDmd!(LabelVarNameCheck!ASTCodegen)(config))
	{
		visitors ~= new LabelVarNameCheck!ASTCodegen(
			fileName,
			config.label_var_same_name_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(LambdaReturnCheck!ASTCodegen)(config))
	{
		visitors ~= new LambdaReturnCheck!ASTCodegen(
			fileName,
			config.lambda_return_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(AlwaysCurlyCheck!ASTCodegen)(config))
	{
		visitors ~= new AlwaysCurlyCheck!ASTCodegen(
			fileName,
			config.always_curly_check == Check.skipTests && !ut,
			config.brace_style == "allman"
		);
	}

	if (moduleName.shouldRunDmd!(StyleChecker!ASTCodegen)(config))
	{
		visitors ~= new StyleChecker!ASTCodegen(
			fileName,
			config.style_check == Check.skipTests && !ut,
			config.module_name_regex
		);
	}

	if (moduleName.shouldRunDmd!(AutoFunctionChecker!ASTCodegen)(config))
	{
		visitors ~= new AutoFunctionChecker!ASTCodegen(
			fileName,
			config.auto_function_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(UnusedParameterCheck!ASTCodegen)(config))
	{
		visitors ~= new UnusedParameterCheck!ASTCodegen(
			fileName,
			config.unused_parameter_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(UnusedVariableCheck!ASTCodegen)(config))
	{
		visitors ~= new UnusedVariableCheck!ASTCodegen(
			fileName,
			config.unused_variable_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(UnmodifiedFinder!ASTCodegen)(config))
	{
		visitors ~= new UnmodifiedFinder!ASTCodegen(
			fileName,
			config.could_be_immutable_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(BodyOnDisabledFuncsCheck!ASTCodegen)(config))
	{
		visitors ~= new BodyOnDisabledFuncsCheck!ASTCodegen(
			fileName,
			config.body_on_disabled_func_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(UselessInitializerChecker!ASTCodegen)(config))
	{
		visitors ~= new UselessInitializerChecker!ASTCodegen(
			fileName,
			config.useless_initializer == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(HasPublicExampleCheck!ASTCodegen)(config))
	{
		visitors ~= new HasPublicExampleCheck!ASTCodegen(
			fileName,
			config.has_public_example == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!LineLengthCheck(config))
	{
		visitors ~= new LineLengthCheck(
			fileName,
			config.long_line_check == Check.skipTests && !ut,
			config.max_line_length
		);
	}

	if (moduleName.shouldRunDmd!(UnusedResultChecker!ASTCodegen)(config))
	{
		visitors ~= new UnusedResultChecker!ASTCodegen(
			fileName,
			config.unused_result == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(VcallCtorChecker!ASTCodegen)(config))
	{
		visitors ~= new VcallCtorChecker!ASTCodegen(
			fileName,
			config.vcall_in_ctor == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!AllManCheck(config))
	{
		visitors ~= new AllManCheck(
			fileName,
			config.allman_braces_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(MismatchedArgumentCheck!ASTCodegen)(config))
	{
		visitors ~= new MismatchedArgumentCheck!ASTCodegen(
			fileName,
			config.mismatched_args_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(IfConstraintsIndentCheck!ASTCodegen)(config))
	{
		visitors ~= new IfConstraintsIndentCheck!ASTCodegen(
			fileName,
			config.if_constraints_indent == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(UndocumentedDeclarationCheck!ASTCodegen)(config))
	{
		visitors ~= new UndocumentedDeclarationCheck!ASTCodegen(
			fileName,
			config.undocumented_declaration_check == Check.skipTests && !ut
		);
	}

	if (moduleName.shouldRunDmd!(FunctionAttributeCheck!ASTCodegen)(config))
	{
		visitors ~= new FunctionAttributeCheck!ASTCodegen(
			fileName,
			config.function_attribute_check == Check.skipTests && !ut
		);
	}

	return visitors;
}

/**
 * Checks whether a module is part of a user-specified include/exclude list.
 *
 * The user can specify a comma-separated list of filters, everyone needs to start with
 * either a '+' (inclusion) or '-' (exclusion).
 *
 * If no includes are specified, all modules are included.
*/
private bool shouldRunDmd(check : BaseAnalyzerDmd)(const char[] moduleName, const ref StaticAnalysisConfig config)
{
	enum string a = check.name;

	if (mixin("config." ~ a) == Check.disabled)
	{
		return false;
	}

	// By default, run the check
	if (!moduleName.length)
	{
		return true;
	}

	auto filters = mixin("config.filters." ~ a);

	// Check if there are filters are defined
	// filters starting with a comma are invalid
	if (filters.length == 0 || filters[0].length == 0)
	{
		return true;
	}

	auto includers = filters.filter!(f => f[0] == '+').map!(f => f[1..$]);
	auto excluders = filters.filter!(f => f[0] == '-').map!(f => f[1..$]);

	// exclusion has preference over inclusion
	if (!excluders.empty && excluders.any!(s => moduleName.canFind(s)))
	{
		return false;
	}

	if (!includers.empty)
	{
		return includers.any!(s => moduleName.canFind(s));
	}

	// by default: include all modules
	return true;
}

version (unittest)
{
	private bool matchesAsmFilters(string moduleName, string filters)
	{
		import std.array : split;

		StaticAnalysisConfig config;
		// it doesn't matter which check we test here
		config.asm_style_check = Check.enabled;
		// this is done automatically by inifiled
		config.filters.asm_style_check = filters.split(",");
		return moduleName.shouldRunDmd!(AsmStyleCheck!ASTCodegen)(config);
	}
}

unittest
{
	// test inclusion
	assert(matchesAsmFilters("std.foo", "+std."));
	// partial matches are ok
	assert(matchesAsmFilters("std.foo", "+bar,+foo"));
	// full as well
	assert(matchesAsmFilters("std.foo", "+bar,+std.foo,+foo"));
	// mismatch
	assert(!matchesAsmFilters("std.foo", "+bar,+banana"));
}

unittest
{
	// test exclusion
	assert(!matchesAsmFilters("std.foo", "-std."));
	assert(!matchesAsmFilters("std.foo", "-bar,-std.foo"));
	assert(!matchesAsmFilters("std.foo", "-bar,-foo"));
	// mismatch
	assert(matchesAsmFilters("std.foo", "-bar,-banana"));

	// test combination (exclusion has precedence)
	assert(!matchesAsmFilters("std.foo", "+foo,-foo"));
	assert(matchesAsmFilters("std.foo", "+foo,-bar"));
	assert(matchesAsmFilters("std.bar.foo", "-barr,+bar"));
}
