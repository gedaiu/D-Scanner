struct Address { string region; }
struct Customer { Address address; }
struct Order { Customer customer; }

string region(Order order)
{
	return order.customer.address.region; /+
	       ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Member chain has 3 links; the maximum is 2. +/
}
