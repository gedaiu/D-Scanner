module dscanner.analysis.mismatched_args;

import dscanner.analysis.base;
import dscanner.analysis.source_range : extentOf;
import std.format : format;
import std.algorithm : countUntil;
import dmd.arraytypes : ArgumentLabels;

/// Checks for mismatched argument and parameter names
extern (C++) final class MismatchedArgumentCheck(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;
	mixin AnalyzerInfo!"mismatched_args_check";

	private enum string KEY = "dscanner.confusing.argument_parameter_mismatch";
	private enum string MSG = "Argument %d is named '%s', but this is the name of parameter %d";

	string[][string] funcsWithParams;
	bool inFunction;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.Module moduleNode)
	{
		import dmd.astcodegen : ASTCodegen;

		auto argVisitor = new ParameterVisitor!(ASTCodegen)(fileName, testCode);
		argVisitor.visit(moduleNode);
		funcsWithParams = argVisitor.funcsWithParams;

		super.visit(moduleNode);
	}

	override void visit(AST.CallExp callExpr)
	{
		super.visit(callExpr);

		auto funcIdent = callExpr.e1.isIdentifierExp();

		if (callExpr.arguments is null || funcIdent is null || funcIdent.ident is null)
		{
			return;
		}

		string funcName = cast(string) funcIdent.ident.toString();

		if ((funcName in funcsWithParams) is null || (*callExpr.arguments).length != funcsWithParams[funcName].length)
		{
			return;
		}

		auto namedArgsPositions = getNamedArgsPositions(callExpr.names, funcName);
		auto args = new string[callExpr.arguments.length];

		foreach (index, arg; *callExpr.arguments)
		{
			auto identifier = arg.isIdentifierExp();

			if (identifier is null)
			{
				continue;
			}

			if (identifier.ident is null)
			{
				return;
			}

			if (index !in namedArgsPositions)
			{
				args[index] = cast(string) identifier.ident.toString();
			}
		}

		foreach_reverse (argIdx, arg; args)
		{
			const parameters = funcsWithParams[funcName];
			const paramIdx = lastParameterIndex(parameters, arg);

			if (paramIdx == parameters.length || argIdx == paramIdx)
			{
				continue;
			}

			addErrorMessage(extentOf(source, (*callExpr.arguments)[argIdx]), KEY,
				MSG.format(argIdx + 1, arg, paramIdx + 1));
			return;
		}
	}

	private extern (D) bool[size_t] getNamedArgsPositions(ArgumentLabels* labels, string funcName)
	{
		bool[size_t] namedArgsPositions;

		if (labels is null || (funcName in funcsWithParams) is null)
		{
			return namedArgsPositions;
		}

		auto funcParams = funcsWithParams[funcName];

		foreach (label; *labels)
		{
			const name = label.name;

			if (name is null)
			{
				continue;
			}

			string argName = cast(string) name.toString();
			const index = funcParams.countUntil(argName);
			namedArgsPositions[index < 0 ? funcParams.length : index] = true;
		}

		return namedArgsPositions;
	}
}

private size_t lastParameterIndex(const string[] parameters, string name)
{
	foreach_reverse (index, parameter; parameters)
	{
		if (parameter == name)
		{
			return index;
		}
	}

	return parameters.length;
}

/// Collects parameter names by function for comparison with call arguments.
extern (C++) final class ParameterVisitor(AST) : BaseAnalyzerDmd
{
	alias visit = BaseAnalyzerDmd.visit;

	public string[][string] funcsWithParams;

	extern (D) this(string fileName, TestCode testCode = TestCode.analyse)
	{
		super(fileName, testCode);
	}

	override void visit(AST.TemplateDeclaration templateDecl)
	{
		if (functionScope.inFunction)
		{
			return;
		}

		functionScope.inFunction = true;
		super.visit(templateDecl);
	}

	override void visit(AST.FuncDeclaration funcDecl)
	{
		if (functionScope.inFunction)
		{
			return;
		}

		functionScope.inFunction = true;
		string lastFunc = functionScope.currentFunc;
		scope (success) functionScope.currentFunc = lastFunc;
		functionScope.currentFunc = cast(string) funcDecl.ident.toString();
		funcsWithParams[functionScope.currentFunc] = [];

		bool ignoreLast = functionScope.ignoreCurrentFunc;
		scope (success) functionScope.ignoreCurrentFunc = ignoreLast;
		functionScope.ignoreCurrentFunc = false;

		super.visit(funcDecl);

		if (functionScope.ignoreCurrentFunc)
		{
			funcsWithParams.remove(functionScope.currentFunc);
		}

	}

	override void visit(AST.Parameter parameter)
	{
		if (parameter.ident is null)
		{
			functionScope.ignoreCurrentFunc = true;
			return;
		}

		funcsWithParams[functionScope.currentFunc] ~= cast(string) parameter.ident.toString();
	}

	private static struct FunctionScope
	{
		string currentFunc;
		bool ignoreCurrentFunc;
		bool inFunction;
	}

	FunctionScope functionScope;
}

unittest
{
	import dscanner.analysis.helpers : assertAnalyzerWarningsDMD;
	import dscanner.analysis.config : StaticAnalysisConfig, Check, disabledConfig;
	import std.stdio : stderr;

	StaticAnalysisConfig sac = disabledConfig();
	sac.mismatched_args_check = Check.enabled;

	assertAnalyzerWarningsDMD(q{
		void foo(int x, int y)
		{
		}

		void bar()
		{
			int x = 1;
			int y = 2;
			foo(y, x); /+
			       ^ [warn]: Argument 2 is named 'x', but this is the name of parameter 1 +/
			foo(y + 1, x); /+
			           ^ [warn]: Argument 2 is named 'x', but this is the name of parameter 1 +/
			foo(y + 1, f(x));
			foo(x: y, y: x);
			foo(y, 0); /+
			    ^ [warn]: Argument 1 is named 'y', but this is the name of parameter 2 +/

			// foo(y: y, x); // TODO: this shouldn't error
			foo(x, y: x); // TODO: this should error
			foo(y, y: x); /+
			    ^ [warn]: Argument 1 is named 'y', but this is the name of parameter 2 +/
		}
	}c, sac);

	stderr.writeln("Unittest for MismatchedArgumentCheck passed.");
}
