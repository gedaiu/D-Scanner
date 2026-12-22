bool isOutside(int value) /+
     ^^^^^^^^^ [warn]: Cyclomatic complexity of this function is 4. +/
{
	if (value < 0) return true;
	return value > 100;
}
