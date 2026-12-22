auto clear(ref int count) /+
^^^^ [warn]: Auto function without return statement, prefer replacing auto with void +/
{
	count = 0;
}
