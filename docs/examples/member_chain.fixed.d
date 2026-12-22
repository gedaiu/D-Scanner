struct Address { string region; }
struct Customer { Address address; }
struct Order { Customer customer; }

string region(Order order)
{
	const address = order.customer.address;
	return address.region;
}
