import std.exception : enforce;

void validate(int count)
{
	enforce(count >= 0, "Negative count");
}
