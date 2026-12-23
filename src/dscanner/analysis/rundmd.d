module dscanner.analysis.rundmd;

import std.algorithm : any, canFind, filter, map;
import std.conv : to;

import dmd.astcodegen;
import dmd.dmodule : Module;
import dmd.frontend;

import dscanner.analysis.config : Check, StaticAnalysisConfig;
import dscanner.analysis.base : BaseAnalyzerDmd, MessageSet, TestCode;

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
import dscanner.analysis.duplicate_code : CloneCollector, DuplicateCodeCheck, CloneLiterals;

version (unittest)
	enum ut = true;
else
	enum ut = false;

/// Parses source into a DMD module for analysis.
Module parseDmdModule(string fileName, string sourceCode)
{
	DmdInitialization.setupDmd();

	auto code = sourceCode;

	if (code[$ - 1] != '\0')
	{
		code ~= '\0';
	}

	auto dmdModule = dmd.frontend.parseModule(cast(const(char)[]) fileName, cast(const (char)[]) code);
	return dmdModule.module_;
}

private struct DmdInitialization
{
	static void setupDmd()
	{
		import std.path : dirName;
		import dmd.globals : global, ImportPathInfo;

		const dmdParentDir = dirName(dirName(dirName(dirName(__FILE_FULL_PATH__))));
		auto dmdDirPath = dmdParentDir ~ "/dmd" ~ "\0";
		auto druntimeDirPath = dmdParentDir ~ "/dmd/druntime/src" ~ "\0";
		global.params.useUnitTests = true;
		global.path.push(ImportPathInfo(dmdDirPath.ptr));
		global.path.push(ImportPathInfo(druntimeDirPath.ptr));
		global.errors = 0;
		initDMD();
		setupIdentifierTables();
	}

	/// Initialize the driver's identifier tables before re-lexing non-ASCII identifiers.
	static void setupIdentifierTables()
	{
		import dmd.common.charactertables : IdentifierCharLookup, IdentifierTable;
		import dmd.globals : global;

		global.compileEnv.cCharLookupTable = IdentifierCharLookup.forTable(IdentifierTable.LR);
		global.compileEnv.dCharLookupTable = IdentifierCharLookup.forTable(IdentifierTable.LR);
	}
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

/// Runs the configured DMD visitors on a parsed module.
MessageSet analyzeDmd(string fileName, ASTCodegen.Module m, const char[] moduleName, const StaticAnalysisConfig config,
	CloneCollector cloneCollector = null)
{
	MessageSet set = new MessageSet;
	auto visitors = AnalyzerSelection(config).visitorsFor(ModuleIdentity(fileName, moduleName), cloneCollector);

	foreach (visitor; visitors)
	{
		m.accept(visitor);

		set.insert(visitor.messages);
	}

	return set;
}

private struct ModuleIdentity
{
	string fileName;
	const(char)[] moduleName;
}

private struct AnalyzerSelection
{
	const StaticAnalysisConfig config;

	BaseAnalyzerDmd[] visitorsFor(ModuleIdentity module_,
		CloneCollector cloneCollector = null)
	{
		import std.algorithm : filter;
		import std.array : array;

		template VisitorType(alias Analyzer)
		{
			static if (__traits(isTemplate, Analyzer))
				alias VisitorType = Analyzer!ASTCodegen;
			else
				alias VisitorType = Analyzer;
		}

		BaseAnalyzerDmd create(alias Analyzer, Options...)(Options options)
		{
			alias Visitor = VisitorType!Analyzer;

			if (!shouldRunDmd!Visitor(module_.moduleName))
			{
				return null;
			}

			return new Visitor(module_.fileName, options);
		}

		BaseAnalyzerDmd configured(alias Analyzer, Options...)(Options options)
		{
			alias Visitor = VisitorType!Analyzer;

			const skipTests = __traits(getMember, config, Visitor.name) == Check.skipTests && !ut;
			return create!Visitor(skipTests ? TestCode.skip : TestCode.analyse, options);
		}

		BaseAnalyzerDmd[] analyzers = [
			create!ObjectConstCheck(),
			create!EnumArrayVisitor(),
			create!DeleteCheck(),
			create!FinalAttributeChecker(),
			create!ImportSortednessCheck(),
			create!IncorrectInfiniteRangeCheck(),
			create!RedundantAttributesCheck(),
			create!LengthSubtractionCheck(),
			create!AliasSyntaxCheck(),
			create!ExplicitlyAnnotatedUnittestCheck(),
			create!ConstructorCheck(),
			configured!AssertWithoutMessageCheck(),
			create!LocalImportCheck(),
			configured!OpEqualsWithoutToHashCheck(),
			configured!TrustTooMuchCheck(),
			create!AutoRefAssignmentCheck(),
			configured!LogicPrecedenceCheck(),
			configured!UnusedLabelCheck(),
			create!BuiltinPropertyNameCheck(),
			configured!PokemonExceptionCheck(),
			configured!BackwardsRangeCheck(),
			configured!ProperlyDocumentedPublicFunctions(),
			configured!RedundantParenCheck(),
			configured!StaticIfElse(),
			configured!UselessAssertCheck(),
			configured!AsmStyleCheck(),
			configured!RedundantStorageClassCheck(),
			configured!NumberStyleCheck(),
			configured!IfElseSameCheck(),
			configured!NestedIfCheck(),
			configured!ElseIfChainCheck(config.max_else_if),
			configured!StatementSpacingCheck(),
			configured!AttributeLineCheck(config.max_line_length),
			configured!CallWrapCheck(config.max_line_length),
			configured!AppendInLoopCheck(),
			configured!ArrayIterationCheck(),
			configured!NonFinalClassCheck(config.non_final_class_extensible),
			configured!MissingNogcCheck(),
			configured!RawLoopCheck(config.raw_loop_functions),
			configured!NestedLoopCheck(),
			configured!EarlyReturnCheck(),
			configured!MaxBooleanOperatorsCheck(config.max_boolean_operators),
			configured!EnforceCheck(),
			configured!CatchControlFlowCheck(),
			configured!PolymorphismCheck(config.min_polymorphism_branches,
				config.polymorphism_ignored_enums),
			configured!MemberChainCheck(config.max_member_chain,
				config.member_chain_value_steps),
			configured!VagueNamesCheck(config.vague_names,
				config.vague_type_suffixes),
			configured!NegativeNamesCheck(config.negative_names_allowed),
			configured!ExplicitReturnTypeCheck(),
			configured!FlagParamsCheck(config.flag_params_ignored_calls),
			configured!ParamMutationCheck(),
			configured!CalleeBelowCallerCheck(),
			configured!DeclareNearUseCheck(config.max_declaration_distance),
			create!MaxCommentLinesCheck(config.max_comment_lines_check == Check.skipTests
				? TestCode.skip : TestCode.analyse,
				CommentLineLimits([
					config.max_line_comment_lines,
					config.max_block_comment_lines,
					config.max_nesting_comment_lines,
					config.max_doc_line_comment_lines,
					config.max_doc_block_comment_lines,
					config.max_doc_nesting_comment_lines,
				])),
			create!CommentedCodeCheck(config.commented_code_check == Check.skipTests
				? TestCode.skip : TestCode.analyse),
			create!ClosingBraceCommentCheck(
				config.closing_brace_comment_check == Check.skipTests ? TestCode.skip : TestCode.analyse),
			configured!HybridClassCheck(),
			configured!HiddenConceptCheck(),
			configured!ForbiddenImportsCheck(config.forbidden_imports),
			configured!CrossLayerImportCheck(config.layers_file),
			configured!ParameterClumpCheck(config.parameter_clump_min_size,
				config.parameter_clump_min_same_primitive),
			configured!FeatureEnvyCheck(config.feature_envy_min_accesses,
				config.feature_envy_ratio,
				config.feature_envy_ignored_types),
			configured!UnusedImportsCheck(),
			configured!DuplicateCodeCheck(config.min_clone_nodes,
				config.clone_ignore_literals ? CloneLiterals.ignore : CloneLiterals.compare,
				cloneCollector),
			configured!UnittestStringNameCheck(),
			create!MaxAssertsCheck(config.max_asserts),
			create!TestConditionalsCheck(),
			create!TestLoopsCheck(),
			create!TestNameShouldCheck(),
			create!DeclarationSpacingCheck(),
			create!NondeterministicTestsCheck(),
			create!ModuleNameMatchesFileCheck(),
			configured!PublicImportOnlyModuleCheck(),
			create!TestImportsSubjectCheck(),
			configured!ForwardingClassCheck(),
			configured!HttpTimeoutCheck(),
			configured!CyclomaticComplexityCheck(config.max_cyclomatic_complexity),
			configured!LabelVarNameCheck(),
			configured!LambdaReturnCheck(),
			configured!AlwaysCurlyCheck(config.brace_style),
			configured!StyleChecker(config.module_name_regex),
			configured!AutoFunctionChecker(),
			configured!UnusedParameterCheck(),
			configured!UnusedVariableCheck(),
			configured!UnmodifiedFinder(),
			configured!BodyOnDisabledFuncsCheck(),
			configured!UselessInitializerChecker(),
			configured!HasPublicExampleCheck(),
			configured!LineLengthCheck(config.max_line_length),
			configured!UnusedResultChecker(),
			configured!VcallCtorChecker(),
			configured!AllManCheck(),
			configured!MismatchedArgumentCheck(),
			configured!IfConstraintsIndentCheck(),
			configured!UndocumentedDeclarationCheck(),
			configured!FunctionAttributeCheck(),
		];

		size_t enabled;

		foreach (analyzer; analyzers)
		{
			if (analyzer !is null)
			{
				analyzers[enabled++] = analyzer;
			}
		}

		return analyzers[0 .. enabled];
	}

	/// Applies module include/exclude filters. Without inclusions, all modules are eligible.
	bool shouldRunDmd(check : BaseAnalyzerDmd)(const char[] moduleName)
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

		// A leading comma leaves the first filter empty and disables filtering.
		if (filters.length == 0 || filters[0].length == 0)
		{
			return true;
		}

		bool hasInclusions;
		bool matchesInclusion;

		foreach (filter; filters)
		{
			const matches = moduleName.canFind(filter[1 .. $]);

			if (filter[0] == '-' && matches)
			{
				return false;
			}

			hasInclusions |= filter[0] == '+';
			matchesInclusion |= filter[0] == '+' && matches;
		}

		return !hasInclusions || matchesInclusion;
	}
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
		return AnalyzerSelection(config).shouldRunDmd!(AsmStyleCheck!ASTCodegen)(moduleName);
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
