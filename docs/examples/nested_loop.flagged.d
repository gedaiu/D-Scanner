int total(int[][] batches)
{
	int sum;
	foreach (batch; batches)
		foreach (score; batch) /+
		^^^^^^^ [warn]: Nested loop; extract the inner loop into a function or use range algorithms. +/
			sum += score;
	return sum;
}
