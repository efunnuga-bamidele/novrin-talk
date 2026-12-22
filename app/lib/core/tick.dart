/// How far a message you sent has got.
enum Tick {
  sending('Sending', 'Still leaving this device.'),
  sent('Sent', 'Resting at your server, halfway across.'),
  delivered('Delivered', 'Landed on their device, not opened yet.'),
  read('Read', 'Opened. The far dot lights up.'),
  failed('Not sent', 'The arc broke off. Tap it to try again.');

  const Tick(this.label, this.meaning);

  /// Spoken by screen readers and shown beside the mark.
  final String label;

  /// One sentence for the legend.
  final String meaning;
}
