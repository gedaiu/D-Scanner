struct Ticket /+
       ^^^^^^ [warn]: 'Ticket' has method 'opEquals', but not 'toHash'. +/
{
	uint id;

	bool opEquals(Ticket other) const { return id == other.id; }
}
