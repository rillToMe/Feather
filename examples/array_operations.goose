fn main() {
    var values: i32[>..] = [];

    values.push(10);
    values.push(20);
    values.push(30);

    print("Values: ", values);
    print("Length: ", values.len);

    values[1] = 99;

    print("After update: ", values);

    values.clear();

    print("After clear: ", values);
    print("Length: ", values.len);
}
