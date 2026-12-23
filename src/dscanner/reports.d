//			Copyright Brian Schott (Hackerpilot) 2012.
// Distributed under the Boost Software License, Version 1.0.
//	  (See accompanying file LICENSE_1_0.txt or copy at
//			http://www.boost.org/LICENSE_1_0.txt)

module dscanner.reports;

import std.json;
import dscanner.analysis.base : AutoFix;
import std.array : split, Appender, appender;

import dscanner.analysis.base : Message, MessageSet, DiagnosticKind;
import dscanner.analysis.stats_collector;

private struct JsonIssueDetails
{
	Message message;

	JSONValue diagnosticsJson()
	{
		auto values = new JSONValue[message.supplemental.length];

		foreach (index, diagnostic; message.supplemental)
		{
			values[index] = JSONValue([
				"fileName": JSONValue(diagnostic.fileName),
				"line": JSONValue(diagnostic.startLine),
				"column": JSONValue(diagnostic.startColumn),
				"index": JSONValue(diagnostic.startIndex),
				"endLine": JSONValue(diagnostic.endLine),
				"endColumn": JSONValue(diagnostic.endColumn),
				"endIndex": JSONValue(diagnostic.endIndex),
				"message": JSONValue(diagnostic.message)
			]);
		}

		return JSONValue(values);
	}

	private static JSONValue replacementsJson(const AutoFix.CodeReplacement[] replacements)
	{
		auto values = new JSONValue[replacements.length];

		foreach (index, replacement; replacements)
		{
			values[index] = JSONValue([
				"range": JSONValue([JSONValue(replacement.range[0]), JSONValue(replacement.range[1])]),
				"newText": JSONValue(replacement.newText)
			]);
		}

		return JSONValue(values);
	}

	JSONValue fixesJson()
	{
		import std.sumtype : match;

		auto values = new JSONValue[message.autofixes.length];

		foreach (index, fix; message.autofixes)
		{
			values[index] = JSONValue([
				"name": JSONValue(fix.name),
				"replacements": fix.replacements.match!(replacementsJson,
					(const AutoFix.ResolveContext _) => JSONValue("resolvable"))
			]);
		}

		return JSONValue(values);
	}
}

private JSONValue reportEntriesJson(Entry)(Entry[] entries)
{
	auto values = new JSONValue[entries.length];

	foreach (index, entry; entries)
	{
		values[index] = entry.toJson();
	}

	return JSONValue(values);
}

/// Collects diagnostics and source metrics for the D-Scanner JSON report.
final class DScannerJsonReporter
{
	/// Diagnostic and classification serialized as one issue.
	struct Issue
	{
		/// Diagnostic emitted by the analyzer.
		Message message;

		/// Classification written to the report.
		string type;

		private static Issue fromMessage(Message message, DiagnosticKind kind = DiagnosticKind.warning)
		{
			// dfmt off
			Issue issue = {
				message: message,
				type : kind == DiagnosticKind.error ? "error" : "warn"
			};
			// dfmt on
			return issue;
		}

		/// Serializes this issue for the report.
		JSONValue toJson()
		{
			auto details = JsonIssueDetails(message);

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
				"supplemental": details.diagnosticsJson(),
				"autofixes": details.fixesJson()
			]);
			// dfmt on

			if (message.checkName !is null)
			{
				js["name"] = JSONValue(message.checkName);
			}

			return js;
		}
	}

	/// Issues accumulated in output order.
	Appender!(Issue[]) _issues;

	/// Starts an empty issue report.
	this()
	{
		_issues = appender!(Issue[]);
	}

	/// Adds all diagnostics from one analysis result.
	void addMessageSet(MessageSet messageSet)
	{
		_issues.reserve(_issues.data.length + messageSet.length);

		foreach (message; messageSet[])
		{
			_issues ~= Issue.fromMessage(message);
		}
	}

	/// Appends a diagnostic with its classification.
	void addMessage(Message message, DiagnosticKind kind = DiagnosticKind.warning)
	{
		_issues ~= Issue.fromMessage(message, kind);
	}

	/// Renders the issues and file statistics as JSON.
	string getContent(AST)(StatsCollector!AST stats, ulong lineOfCodeCount)
	{
		JSONValue result = [
			"issues" : reportEntriesJson(_issues.data),
			"interfaceCount": JSONValue(stats.counts.interfaceCount),
			"classCount": JSONValue(stats.counts.classCount),
			"functionCount": JSONValue(stats.counts.functionCount),
			"templateCount": JSONValue(stats.counts.templateCount),
			"structCount": JSONValue(stats.counts.structCount),
			"statementCount": JSONValue(stats.counts.statementCount),
			"lineOfCodeCount": JSONValue(lineOfCodeCount),
			"undocumentedPublicSymbols": JSONValue(stats.counts.undocumentedPublicSymbols)
		];
		return result.toPrettyString();
	}
}

/// Collects diagnostics in SonarQube's generic issue format.
final class SonarQubeGenericIssueDataReporter
{
	/// SonarQube issue category.
	enum Type
	{
		/// A defect affecting correctness.
		bug = "BUG",
		/// A security issue.
		vulnerability = "VULNERABILITY",
		/// A maintainability issue.
		codeSmell = "CODE_SMELL"
	}

	/// Impact level used by the SonarQube report.
	enum Severity
	{
		/// Issue with blocking impact.
		blocker = "BLOCKER",
		/// Issue with critical impact.
		critical = "CRITICAL",
		/// Issue with major impact.
		major = "MAJOR",
		/// Issue with minor impact.
		minor = "MINOR",
		/// Informational finding.
		info = "INFO"
	}

	/// Fields serialized for one SonarQube issue.
	struct Issue
	{
		/// Identifier of the analyzer that produced the issue.
		string engineId;

		/// Identifier of the check that raised the issue.
		string ruleId;

		/// Main diagnostic location.
		Location primaryLocation;

		/// SonarQube classification of this finding.
		string type;

		/// Reported impact level.
		string severity;

		/// Estimated remediation time in minutes.
		int effortMinutes;

		/// Related locations supporting the primary finding.
		Location[] secondaryLocations;

		private static Issue fromMessage(Message message, DiagnosticKind kind = DiagnosticKind.warning)
		{
			// dfmt off
			auto locations = new Location[message.supplemental.length];

			foreach (index, diagnostic; message.supplemental)
			{
				locations[index] = Location.fromDiagnostic(diagnostic);
			}

			const key = message.key;
			const parts = key.split(".");
			const isStyle = parts.length > 1 && parts[1] == "style";
			const defaultSeverity = isStyle ? Severity.minor : Severity.major;
			Issue issue = {
				engineId: "dscanner",
				ruleId: key,
				severity: kind == DiagnosticKind.error ? Severity.blocker : defaultSeverity,
				type: isStyle ? Type.codeSmell : Type.bug,
				primaryLocation: Location.fromDiagnostic(message.diagnostic),
				secondaryLocations: locations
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
				"secondaryLocations": reportEntriesJson(secondaryLocations),
			]);
			// dfmt on
		}
	}

	/// Source location and its explanatory text.
	struct Location
	{
		/// Explanation displayed at this location.
		string message;

		/// Path to the affected source file.
		string filePath;

		/// Coordinates delimiting the affected text.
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

	/// Coordinates of a diagnostic span in SonarQube format.
	struct TextRange
	{
		/// First affected source line.
		long startLine;

		/// Last affected source line.
		long endLine;

		/// Column where the span begins.
		long startColumn;

		/// Column where the span ends.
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

	/// Issues queued for serialization.
	Appender!(Issue[]) _issues;

	/// Starts an empty issue report.
	this()
	{
		_issues = appender!(Issue[]);
	}

	/// Adds the diagnostics from one analysis result.
	void addMessageSet(MessageSet messageSet)
	{
		_issues.reserve(_issues.data.length + messageSet.length);

		foreach (message; messageSet[])
		{
			_issues ~= Issue.fromMessage(message);
		}
	}
	
	/// Appends a diagnostic after converting it to a SonarQube issue.
	void addMessage(Message message, DiagnosticKind kind = DiagnosticKind.warning)
	{
		_issues ~= Issue.fromMessage(message, kind);
	}

	string getContent()
	{
		JSONValue result = [
			"issues" : reportEntriesJson(_issues.data)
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

	const issue = sonarIssueFor(message);

	assert(issue["primaryLocation"]["textRange"]
		== parseJSON(`{"startLine": 2, "endLine": 2, "startColumn": 13, "endColumn": 28}`));
	assert(issue["secondaryLocations"][0]["textRange"]
		== parseJSON(`{"startLine": 3, "endLine": 3, "startColumn": 0, "endColumn": 5}`));
}

unittest
{
	auto message = Message(Message.Diagnostic.from("a.d", [0, 0], 1, [0, 0], "syntax"), "dscanner.syntax");

	assert(sonarIssueFor(message)["primaryLocation"]["textRange"]
		== parseJSON(`{"startLine": 1, "endLine": 1, "startColumn": 0, "endColumn": 0}`));
}

unittest
{
	auto style = sonarIssueFor(Message(Message.Diagnostic.from("a.d", [0, 0], 1, [1, 1], "m"), "dscanner.style.x"));
	auto other = sonarIssueFor(Message(Message.Diagnostic.from("a.d", [0, 0], 1, [1, 1], "m"),
		"dscanner.suspicious.x"));

	assert(style["type"].str == "CODE_SMELL" && style["severity"].str == "MINOR");
	assert(other["type"].str == "BUG" && other["severity"].str == "MAJOR");
}
