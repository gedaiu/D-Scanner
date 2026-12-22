@trusted: /+
^^^^^^^^ [warn]: Trusting a whole scope is a bad idea, `@trusted` should only be attached to the functions individually +/
uint floatBits(float value)
{
	return *cast(uint*) &value;
}
