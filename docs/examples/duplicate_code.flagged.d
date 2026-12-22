int partsTotal(int[] parts, int credit) {
	int total;
	foreach (price; parts)
		total += price > 0 ? price + price / 10 : 0;
	return total > credit ? total - credit : 0;
} /+
^ [warn]: Code duplicated at duplicate_code_example.d(9:41); extract a shared function. +/

int laborTotal(int[] rates, int credit) {
	int total;
	foreach (price; rates)
		total += price > 0 ? price + price / 10 : 0;
	return total > credit ? total - credit : 0;
} /+
^ [warn]: Code duplicated at duplicate_code_example.d(1:41); extract a shared function. +/
