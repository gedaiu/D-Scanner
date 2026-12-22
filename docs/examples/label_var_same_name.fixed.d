void drain(int[] batches)
{
	batchesLoop: foreach (count; batches)
	{
		int remaining = count;
		if (!remaining) break batchesLoop;
	}
}
