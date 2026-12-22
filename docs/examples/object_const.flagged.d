struct Ticket
{
	string toString() { return "ticket"; } /+
	       ^^^^^^^^ [warn]: Methods 'opCmp', 'toHash', 'opEquals', 'opCast', and/or 'toString' are non-const. +/
}
