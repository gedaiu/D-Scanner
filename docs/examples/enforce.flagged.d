void validate(int count)
{
	if (count < 0) throw new Exception("Negative count"); /+
	^^ [warn]: if-throw can be replaced with enforce. +/
}
