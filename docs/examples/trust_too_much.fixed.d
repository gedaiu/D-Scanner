uint floatBits(float value) @trusted
{
	return *cast(uint*) &value;
}
