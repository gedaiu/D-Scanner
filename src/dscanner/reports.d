//			Copyright Brian Schott (Hackerpilot) 2012.
// Distributed under the Boost Software License, Version 1.0.
//	  (See accompanying file LICENSE_1_0.txt or copy at
//			http://www.boost.org/LICENSE_1_0.txt)

module dscanner.reports;

import std.json;
import std.algorithm : map;
import std.array : split, array, Appender, appender;

import dscanner.analysis.base : Message, MessageSet;
import dscanner.analysis.stats_collector;

class DScannerJsonReporter
{
	struct Issue
	{
		Message message;
		string type;

		private static Issue fromMessage(Message message, bool isError = false)
		{
			// dfmt off
			Issue issue = {
				message: message,
				type : isError ? "error" : "warn"
			};
			// dfmt on
			return issue;
		}

		/// Serializes this issue for the report.
		JSONValue toJson()
		{
			import std.sumtype : match;
			import dscanner.analysis.base : AutoFix;

			// dfmt off
			JSONValue js = JSONValue([
				"key": JSONValue(message.key),
				"fileName": JSONValue(message.fileName),
				"line": JSONValue(message.startLine),
				"column": JSONValue(message.startColumn),
				"index": JSONValue(message.startIndex),
				"endLine": JSONValue(message.endLine),
				"endColumn": JSONValue(message.endColumn),
				"endIndex": JSONValue(message.endIndex),
				"message": JSONValue(message.message),
				"type": JSONValue(type),
				"supplemental": JSONValue(
					message.supplemental.map!(a =>
						JSONValue([
							"fileName": JSONValue(a.fileName),
							"line": JSONValue(a.startLine),
							"column": JSONValue(a.startColumn),
							"index": JSONValue(a.startIndex),
							"endLine": JSONValue(a.endLine),
							"endColumn": JSONValue(a.endColumn),
							"endIndex": JSONValue(a.endIndex),
							"message": JSONValue(a.message),
						])
					).array
				),
				"autofixes": JSONValue(
					message.autofixes.map!(a =>
						JSONValue([
							"name": JSONValue(a.name),
							"replacements": a.replacements.match!(
								(const AutoFix.CodeReplacement[] replacements) => JSONValue(
									replacements.map!(r => JSONValue([
										"range": JSONValue([
											JSONValue(r.range[0]),
											JSONValue(r.range[1])
										]),
										"newText": JSONValue(r.newText)
									])).array
								),
								(const AutoFix.ResolveContext _) => JSONValue(
									"resolvable"
								)
							)
						])
					).array
				)
			]);
			// dfmt on

			if (message.checkName !is null)
			{
				js["name"] = JSONValue(message.checkName);
			}

			return js;
		}
	}

	private Appender!(Issue[]) _issues;

	this()
	{
		_issues = appender!(Issue[]);
	}

	void addMessageSet(MessageSet messageSet)
	{
		_issues.reserve(_issues.data.length + messageSet.length);

		foreach (message; messageSet[])
		{
			_issues ~= Issue.fromMessage(message);
		}
	}

	void addMessage(Message message, bool isError = false)
	{
		_issues ~= Issue.fromMessage(message, isError);
	}

	string getContent(AST)(StatsCollector!AST stats, ulong lineOfCodeCount)
	{
		JSONValue result = [
			"issues" : JSONValue(_issues.data.map!(issue => issue.toJson()).array),
			"interfaceCount": JSONValue(stats.interfaceCount),
			"classCount": JSONValue(stats.classCount),
			"functionCount": JSONValue(stats.functionCount),
			"templateCount": JSONValue(stats.templateCount),
			"structCount": JSONValue(stats.structCount),
			"statementCount": JSONValue(stats.statementCount),
			"lineOfCodeCount": JSONValue(lineOfCodeCount),
			"undocumentedPublicSymbols": JSONValue(stats.undocumentedPublicSymbols)
		];
		return result.toPrettyString();
	}
}

class SonarQubeGenericIssueDataReporter
{
	enum Type
	{
		bug = "BUG",
		vulnerability = "VULNERABILITY",
		codeSmell = "CODE_SMELL"
	}

	enum Severity
	{
		blocker = "BLOCKER",
		critical = "CRITICAL",
		major = "MAJOR",
		minor = "MINOR",
		info = "INFO"
	}

	struct Issue
	{
		string engineId;
		string ruleId;
		Location primaryLocation;
		string type;
		string severity;
		int effortMinutes;
		Location[] secondaryLocations;

		private static Issue fromMessage(Message message, bool isError = false)
		{
			// dfmt off
			const key = message.key;
			const parts = key.split(".");
			const isStyle = parts.length > 1 && parts[1] == "style";
			const severity = isStyle ? Severity.minor : Severity.major;
			Issue issue = {
				engineId: "dscanner",
				ruleId: key,
				severity: isError ? Severity.blocker : severity,
				type: isStyle ? Type.codeSmell : Type.bug,
				primaryLocation: Location.fromDiagnostic(message.diagnostic),
				secondaryLocations: message.supplemental.map!(Location.fromDiagnostic).array
			};
			// dfmt on
			return issue;
		}

		/// Serializes this issue for the report.
		JSONValue toJson()
		{
			// dfmt off
			return JSONValue([
				"engineId": JSONValue(engineId),
				"ruleId": JSONValue(ruleId),
				"severity": JSONValue(severity),
				"type": JSONValue(type),
				"primaryLocation": primaryLocation.toJson(),
				"secondaryLocations": JSONValue(secondaryLocations.map!(location => location.toJson()).array),
			]);
			// dfmt on
		}
	}

	struct Location
	{
		string message;
		string filePath;
		TextRange textRange;

		/// Serializes the file path, message, and text range.
		JSONValue toJson()
		{
			return JSONValue([
				"message": JSONValue(message),
				"filePath": JSONValue(filePath),
				"textRange": JSONValue([
					"startLine": JSONValue(textRange.startLine),
					"endLine": JSONValue(textRange.endLine),
					"startColumn": JSONValue(textRange.startColumn),
					"endColumn": JSONValue(textRange.endColumn)
				]),
			]);
		}

		private static Location fromDiagnostic(Message.Diagnostic diag)
		{
			return Location(diag.message, diag.fileName,
				TextRange.fromDiagnostic(diag));
		}
	}

	struct TextRange
	{
		long startLine;
		long endLine;
		long startColumn;
		long endColumn;

		private static TextRange fromDiagnostic(Message.Diagnostic diagnostic)
		{
			static long zeroBased(size_t oneBasedColumn)
			{
				return oneBasedColumn > 0 ? oneBasedColumn - 1 : 0;
			}

			return TextRange(diagnostic.startLine, diagnostic.endLine,
				zeroBased(diagnostic.startColumn), zeroBased(diagnostic.endColumn));
		}
	}

	private Appender!(Issue[]) _issues;

	this()
	{
		_issues = appender!(Issue[]);
	}

	void addMessageSet(MessageSet messageSet)
	{
		_issues.reserve(_issues.data.length + messageSet.length);

		foreach (message; messageSet[])
		{
			_issues ~= Issue.fromMessage(message);
		}
	}
	
	void addMessage(Message message, bool isError = false)
	{
		_issues ~= Issue.fromMessage(message, isError);
	}

	string getContent()
	{
		JSONValue result = [
			"issues" : JSONValue(_issues.data.map!(issue => issue.toJson()).array)
		];
		return result.toPrettyString();
	}
}

version (unittest)
{
	private JSONValue sonarIssueFor(Message message)
	{
		auto reporter = new SonarQubeGenericIssueDataReporter();
		reporter.addMessage(message);
		return parseJSON(reporter.getContent())["issues"][0];
	}
}

unittest
{
	auto message = Message(Message.Diagnostic.from("a.d", [13, 28], 2, [14, 29], "primary"), "dscanner.style.x");
	message.supplemental = [Message.Diagnostic.from("b.d", [0, 5], 3, [1, 6], "twin")];

	auto issue = sonarIssueFor(message);

	assert(issue["primaryLocation"]["textRange"] == parseJSON(`{"startLine": 2, "endLine": 2, "startColumn": 13, "endColumn": 28}`));
	assert(issue["secondaryLocations"][0]["textRange"] == parseJSON(`{"startLine": 3, "endLine": 3, "startColumn": 0, "endColumn": 5}`));
}

unittest
{
	auto message = Message(Message.Diagnostic.from("a.d", [0, 0], 1, [0, 0], "syntax"), "dscanner.syntax");

	assert(sonarIssueFor(message)["primaryLocation"]["textRange"] == parseJSON(`{"startLine": 1, "endLine": 1, "startColumn": 0, "endColumn": 0}`));
}

unittest
{
	auto style = sonarIssueFor(Message(Message.Diagnostic.from("a.d", [0, 0], 1, [1, 1], "m"), "dscanner.style.x"));
	auto other = sonarIssueFor(Message(Message.Diagnostic.from("a.d", [0, 0], 1, [1, 1], "m"), "dscanner.suspicious.x"));

	assert(style["type"].str == "CODE_SMELL" && style["severity"].str == "MINOR");
	assert(other["type"].str == "BUG" && other["severity"].str == "MAJOR");
}
