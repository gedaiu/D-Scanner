bool hasNext(size_t index, int[] scores)
{
	return index < scores.length - 1; /+
	               ^^^^^^^^^^^^^^^^^ [warn]: Avoid subtracting from '.length' as it may be unsigned. +/
}
