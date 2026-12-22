void countReady(bool ready, ref int count)
{
	if (ready) /+
	^^ [warn]: Function body is a single if; invert the condition and return early. +/
	{
		count++;
	}
}
