use v5.30;
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempfile);
use IPC::Open3;
use Symbol qw(gensym);
use JSON::PP;
use FindBin;
use File::Spec;

my $base = File::Spec->catdir($FindBin::Bin, '..');
my $cli = File::Spec->catfile($base, 'closure.pl');
my $example = File::Spec->catfile($base, 'examples', 'warehouse.json');
my $json = JSON::PP->new->canonical->utf8;
sub run {
    my ($input) = @_;
    my ($fh, $path) = tempfile(UNLINK => 1);
    binmode $fh;
    print {$fh} $input;
    close $fh;
    my $err = gensym;
    my $pid = open3(my $in, my $out, $err, $^X, $cli, $path);
    close $in;
    local $/;
    my $stdout = <$out> // '';
    my $stderr = <$err> // '';
    waitpid($pid, 0);
    return ($? >> 8, $stdout, $stderr);
}
open my $f, '<:raw', $example or die $!;
my $bytes = do { local $/; <$f> };
close $f;

my ($exit, $out, $err) = run($bytes);
is($exit, 0, 'synthetic warehouse demo succeeds');
is($err, '', 'successful CLI gives no diagnostics');
my $cols = $json->decode($out)->{tables};
is_deeply([map $_->{staff_id}, @{$cols->{staff}{rows}}], [qw(lead picker)], 'two-node cycle traversed once');
is_deeply($cols->{warehouse}{rows}, [{region=>'north',warehouse_id=>1}], 'composite reference pulls the exact warehouse; null part skips lookup');
is_deeply([map $_->{shipment_id}, @{$cols->{shipment}{rows}}], ['demo-018','demo-019'], 'only planned seed and required parents included');
is(scalar @{$cols->{shipment_item}{rows}}, 1, 'dependent fixture seed retained');
is_deeply([run($out)], [0,$out,''], 'output is a self-contained idempotent input');

my $d = $json->decode($bytes);
$d->{seeds} = [reverse @{$d->{seeds}}, $d->{seeds}[0]];
for my $t (values %{$d->{tables}}) { $t->{rows} = [reverse @{$t->{rows}}] }
is_deeply([run($json->encode($d))], [0,$out,''], 'selection order, duplicates and row order do not perturb output');

$d = $json->decode($bytes);
$d->{tables}{warehouse}{rows}[0]{warehouse_id} = "1";
($exit,$out,$err) = run($json->encode($d));
is($exit, 1, 'numeric and string key values do not match');
is($out, '', 'no invalid fixture emitted');
like($err, qr/Missing reference: shipment .* -> warehouse \["north",1\]/, 'missing composite foreign key is explicit');

$d = $json->decode($bytes);
push @{$d->{seeds}}, {table=>'shipment',key=>['not-there']};
($exit,$out,$err) = run($json->encode($d));
is($exit, 1, 'missing seed reported');
like($err, qr/Missing seed: shipment \["not-there"\]/, 'missing seed diagnostic identifies key');

$d = $json->decode($bytes);
push @{$d->{tables}{staff}{rows}}, $d->{tables}{staff}{rows}[0];
($exit,$out,$err) = run($json->encode($d));
is($exit, 2, 'duplicate primary key rejects input');
like($err, qr/duplicate primary key/, 'duplicate diagnostic');
is($out, '', 'no output from invalid input');

$d = $json->decode($bytes);
delete $d->{tables}{shipment}{rows}[1]{region};
($exit,$out,$err) = run($json->encode($d));
is($exit, 2, 'omitted join field is not treated as null');
like($err, qr/omits foreign-key field region/, 'missing column is identified');

$d = $json->decode($bytes);
$d->{seeds} = [];
($exit,$out,$err) = run($json->encode($d));
is($exit, 0, 'empty seed list legal');
is_deeply([map scalar @{$_->{rows}}, values %{$json->decode($out)->{tables}}], [0,0,0,0], 'all schemas retained with empty rows');

($exit,$out,$err) = run('{');
is($exit, 2, 'malformed JSON rejected');
like($err, qr/^Invalid input:/, 'bad syntax diagnostic');
done_testing;
