"""Rebuild with coremltools 9 and numpy. No user photos or external weights.

Learn per-topic decisions from simulated Vision confidence pairs. A strong
label or two corroborating weaker labels should pass. Independent logistic
outputs let one image belong to multiple albums. This models editorial
thresholds, not calibrated probabilities from real photo data.
"""
from pathlib import Path
import numpy as np
from coremltools.models import datatypes, neural_network, utils

topics = "food pets nature vehicles buildings people flowers beaches".split()
rng = np.random.default_rng(103)
samples = np.sort(rng.random((12000, 2)), axis=1)[:, ::-1]
x = np.column_stack((samples, np.ones(len(samples))))
weights = np.zeros((8, 16))
bias = np.zeros(8)
for i, threshold in enumerate([.43, .44, .44, .45, .49, .48, .44, .46]):
    a, b = samples.T
    y = (a >= threshold) | ((a >= threshold - .14) & (b >= .22))
    w = np.zeros(3)
    for _ in range(1200):
        w -= 2 * x.T @ (1 / (1 + np.exp(-x @ w)) - y) / len(y)
    weights[i, 2*i:2*i+2] = w[:2]
    bias[i] = w[2]
    assert ((x @ w > 0) == y).mean() > .94

builder = neural_network.NeuralNetworkBuilder(
    [('evidence', datatypes.Array(16))], [('scores', datatypes.Array(8))])
builder.add_inner_product('fusion', weights, bias, 16, 8, True, 'evidence', 'logits')
builder.add_activation('independent', 'SIGMOID', 'logits', 'scores')
spec = builder.spec
spec.description.metadata.shortDescription = 'Keepora multi-label fusion of ranked Vision evidence'
spec.description.metadata.userDefined['topics'] = ' '.join(topics)
path = Path(__file__).resolve().parents[1] / 'PhotoCleaner/AlbumEvidence.mlmodel'
utils.save_spec(spec, str(path))
layer = utils.load_spec(str(path)).neuralNetwork.layers[0].innerProduct
matrix = np.array(layer.weights.floatValue).reshape(8,16)
def predict(values):
    return matrix @ np.array(values).flatten() + np.array(layer.bias.floatValue) > 0
assert not predict([[.12, .05]]*8).any()
for i in range(8):
    for pair in [[.8, 0], [.38, .32]]:
        values = np.zeros((8,2))
        values[i] = pair
        assert np.array_equal(np.where(predict(values))[0], [i])
assert predict([[.85,0]]*8).all()
print("Verified serialized weights for 8 topics and overlapping predictions")
