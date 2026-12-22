struct Ticket
{
	uint id;

	bool opEquals(Ticket other) const { return id == other.id; }

	size_t toHash() const nothrow @safe { return id; }
}
