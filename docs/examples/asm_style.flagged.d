int loadSecond()
{
	int[2] samples = [4, 8];
	int result;
	asm
	{
		mov EAX, samples[4]; /+
		         ^^^^^^^^^^ [warn]: This is confusing because it looks like an array index. Rewrite a[1] as [a + 1] to clarify. +/
		mov result, EAX;
	}
	return result;
}
