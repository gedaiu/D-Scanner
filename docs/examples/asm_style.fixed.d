int loadSecond()
{
	int[2] samples = [4, 8];
	int result;
	asm
	{
		mov EAX, [samples + 4];
		mov result, EAX;
	}
	return result;
}
